// `NetworkBypassModeTests` from native-ios/TEGNALTests/NetworkBypassTests.swift: Strong Network
// Security's three switches, one per viewing mode, and image mode's quiet route reset.

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_models.dart';
import 'package:tegnal/core/content/content_errors.dart';
import 'package:tegnal/core/content/content_transport.dart';
import 'package:tegnal/core/content/encrypted_hello_fetcher.dart';
import 'package:tegnal/core/content/manga_urls.dart' show ContentPreferences;
import 'package:tegnal/core/support/network_bypass.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/privacy_settings.dart';

class _Fetcher implements HttpFetcher {
  _Fetcher(this.name, {this.fails = false});
  final String name;
  bool fails;
  final calls = <String>[];

  @override
  Future<HttpReply> send(HttpExchange request) async {
    calls.add(request.url.host);
    if (fails) throw const NetworkError(NetworkErrorCode.networkConnectionLost);
    return HttpReply(statusCode: 200, headers: const {}, body: Stream.value(name.codeUnits));
  }
}

HttpExchange _get(String host) => HttpExchange(method: 'GET', url: Uri.parse('https://$host/'), headers: const {}, timeout: const Duration(seconds: 1));

void main() {
  setUp(() => ContentPreferences.defaults = MemoryPreferences());
  tearDown(() async => NetworkBypass.proxy.stop());

  void set({required bool image, required bool comics, required bool video}) {
    ContentPreferences.defaults
      ..set(NetworkBypass.key(BypassMode.image), image)
      ..set(NetworkBypass.key(BypassMode.comics), comics)
      ..set(NetworkBypass.key(BypassMode.video), video);
  }

  test('the old switch seeds every mode once', () {
    final defaults = MemoryPreferences();
    for (final mode in BypassMode.values) {
      expect(NetworkBypass.isOnFor(mode, defaults), isTrue, reason: 'on by default');
    }
    defaults.set(NetworkBypass.legacyKey, false);
    for (final mode in BypassMode.values) {
      expect(NetworkBypass.isOnFor(mode, defaults), isFalse, reason: 'read through before the move');
    }
    defaults.set(NetworkBypass.key(BypassMode.video), true);
    NetworkBypass.migrate(defaults);
    expect(defaults.object(NetworkBypass.legacyKey), isNull, reason: 'the old switch is gone');
    expect(defaults.boolean(NetworkBypass.key(BypassMode.image)), isFalse);
    expect(defaults.boolean(NetworkBypass.key(BypassMode.comics)), isFalse);
    expect(defaults.boolean(NetworkBypass.key(BypassMode.video)), isTrue, reason: 'a mode already set keeps its own value');

    defaults
      ..set(NetworkBypass.legacyKey, true)
      ..set(NetworkBypass.key(BypassMode.image), false);
    NetworkBypass.migrate(defaults);
    expect(NetworkBypass.isOnFor(BypassMode.image, defaults), isFalse, reason: 'a stray old value never overrides a mode');
  });

  test('each mode has the split route only while its own switch is on', () async {
    await NetworkBypass.proxy.start();
    expect(NetworkBypass.proxy.port, isNotNull);
    set(image: false, comics: true, video: false);
    expect(NetworkBypass.isOn, isTrue, reason: 'the proxy runs while any mode wants it');
    expect(NetworkBypass.portFor(BypassMode.image), isNull);
    expect(NetworkBypass.portFor(BypassMode.comics), NetworkBypass.proxy.port);
    expect(NetworkBypass.portFor(BypassMode.video), isNull);
    expect(NetworkBypass.port, NetworkBypass.proxy.port, reason: 'a request of no mode yet takes it while any mode is on');

    // Image mode's split route answers as a cut connection, so the next route in line is tried.
    expect(() => SplitHelloFetcher(mode: BypassMode.image).send(_get('filtered.example')), throwsA(isA<NetworkError>()));

    set(image: false, comics: false, video: false);
    expect(NetworkBypass.isOn, isFalse);
    expect(NetworkBypass.port, isNull);
    expect(EncryptedDNS.choices, contains(EncryptedDNS.off));
  });

  test('every mode\'s routed fetcher shares the websites remembered as filtered', () async {
    final preferences = MemoryPreferences();
    final plain = _Fetcher('plain', fails: true), comicsSplit = _Fetcher('comics'), imageSplit = _Fetcher('image');
    final routed = FilteredNetworkFetcher(primary: plain, fallback: _Fetcher('any'), preferences: preferences);
    final comics = FilteredNetworkFetcher.sharing(routed, primary: plain, fallback: comicsSplit);
    final image = FilteredNetworkFetcher.sharing(routed, primary: plain, fallback: imageSplit);
    expect(String.fromCharCodes(await (await comics.send(_get('filtered.example'))).body.first), 'comics');
    expect(image.prefersFallback('filtered.example'), isTrue, reason: 'a website filtered for one mode is filtered for all');
    expect(String.fromCharCodes(await (await image.send(_get('filtered.example'))).body.first), 'image', reason: 'each through its own split route');
    expect(plain.calls, ['filtered.example'], reason: 'the plain route is skipped for a remembered website');
    routed.forgetSite('filtered.example');
    expect(comics.prefersFallback('filtered.example'), isFalse, reason: 'Reset Website Routes reaches every mode');
  });

  test('web views follow the mode of the one opening', () async {
    await NetworkBypass.proxy.start();
    set(image: false, comics: true, video: true);
    await NetworkBypass.useWebFor(BypassMode.image);
    expect(NetworkBypass.webPort, isNull);
    await NetworkBypass.useWebFor(BypassMode.comics);
    expect(NetworkBypass.webPort, NetworkBypass.proxy.port);
    await NetworkBypass.set(BypassMode.comics, false);
    expect(NetworkBypass.webPort, isNull, reason: 'a changed switch applies to the web views at once');
    NetworkBypass.webMode = null;
  });

  test('a connection failure resets the route and is asked once more', () async {
    var calls = 0;
    final resets = <String?>[];
    final answer = await RouteReset.retryingOnce('img.example.test', () async {
      calls++;
      if (calls == 1) throw const NetworkError(NetworkErrorCode.secureConnectionFailed);
      return 7;
    }, reset: resets.add);
    expect(answer, 7);
    expect(calls, 2);
    expect(resets, ['img.example.test']);

    // A second failure is the answer: no loop.
    calls = 0;
    resets.clear();
    await expectLater(
      RouteReset.retryingOnce<int>('img.example.test', () async {
        calls++;
        throw NetworkError(calls == 1 ? NetworkErrorCode.timedOut : NetworkErrorCode.cannotFindHost);
      }, reset: resets.add),
      throwsA(const NetworkError(NetworkErrorCode.cannotFindHost)),
    );
    expect(calls, 2);
    expect(resets, hasLength(1));

    // Refusals and checks keep today's flow: no reset, no second try.
    for (final refusal in <Object>[
      const BooruError(BooruErrorKind.validationRequired),
      const BooruError(BooruErrorKind.rateLimited),
      const NetworkError(NetworkErrorCode.cancelled),
      const NetworkError(NetworkErrorCode.cannotParseResponse),
    ]) {
      calls = 0;
      resets.clear();
      await expectLater(
        RouteReset.retryingOnce<int>('img.example.test', () async {
          calls++;
          throw refusal;
        }, reset: resets.add),
        throwsA(refusal),
      );
      expect(calls, 1, reason: '$refusal');
      expect(resets, isEmpty, reason: '$refusal');
    }
  });

  test('resetting a website ends its pause and forgets its route', () async {
    final routed = FilteredNetworkFetcher.routed = FilteredNetworkFetcher(primary: _Fetcher('plain', fails: true), fallback: _Fetcher('split'));
    addTearDown(() => FilteredNetworkFetcher.routed = null);
    await routed.send(_get('img.reset.example'));
    expect(routed.prefersFallback('img.reset.example'), isTrue);
    SiteCooldown.shared.refused('img.reset.example', retryAfter: const Duration(seconds: 60));
    expect(SiteCooldown.shared.cooling('img.reset.example'), isNotNull);
    RouteReset.reset('img.reset.example');
    expect(routed.prefersFallback('img.reset.example'), isFalse);
    expect(SiteCooldown.shared.cooling('img.reset.example'), isNull);
  });
}
