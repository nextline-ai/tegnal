import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tegnal/core/support/secure_secret_store.dart';
import 'package:tegnal/core/sync/desktop_google_auth.dart';

const _scope = 'https://www.googleapis.com/auth/drive.file';

/// Google's token and user-info endpoints, answering like Google does.
MockClient _google({List<Map<String, String>>? posts, List<String>? revokes, bool revoked = false, String scope = 'openid email $_scope'}) => MockClient((request) async {
  if (request.url.path == '/token') {
    final body = Uri.splitQueryString(request.body);
    posts?.add(body);
    if (body['grant_type'] == 'refresh_token') {
      if (revoked) return http.Response(jsonEncode({'error': 'invalid_grant'}), 400);
      return http.Response(jsonEncode({'access_token': 'renewed', 'expires_in': 3600, 'token_type': 'Bearer'}), 200);
    }
    return http.Response(jsonEncode({'access_token': 'first', 'refresh_token': 'refresh-1', 'expires_in': 3600, 'scope': scope}), 200);
  }
  if (request.url.path == '/v1/userinfo') {
    expect(request.headers['Authorization'], 'Bearer first');
    return http.Response(jsonEncode({'sub': 'user-1', 'email': 'person@example.com'}), 200);
  }
  if (request.url.path == '/revoke') {
    revokes?.add(Uri.splitQueryString(request.body)['token']!);
    return http.Response('', 200);
  }
  return http.Response('', 404);
});

/// A browser that signs in at once and follows Google's redirect back to the app, optionally with a changed state.
Future<bool> Function(Uri) _browser({String? state, String? error, List<Uri>? opened}) => (page) async {
  opened?.add(page);
  final query = page.queryParameters;
  final callback = Uri.parse(query['redirect_uri']!).replace(queryParameters: {
    if (error == null) 'code': 'the-code' else 'error': error,
    'state': state ?? query['state']!,
  });
  final client = HttpClient();
  final request = await client.getUrl(callback);
  await (await request.close()).drain<void>();
  client.close();
  return true;
};

DesktopGoogleAuth _auth({required http.Client client, required Future<bool> Function(Uri) browser, SecureStorage? storage, DateTime Function()? now}) =>
    DesktopGoogleAuth(clientID: 'client-id', clientSecret: 'client-secret', scopes: const [_scope], storage: storage ?? MemorySecureStorage(), client: client, openBrowser: browser, now: now);

void main() {
  test('needs both the desktop client ID and its secret', () {
    expect(DesktopGoogleAuth(clientID: 'id', clientSecret: '', scopes: const [_scope]).isConfigured, isFalse);
    expect(DesktopGoogleAuth(clientID: '', clientSecret: 'secret', scopes: const [_scope]).isConfigured, isFalse);
    expect(DesktopGoogleAuth(clientID: 'id', clientSecret: 'secret', scopes: const [_scope]).isConfigured, isTrue);
  });

  test('signs in through the browser with PKCE and keeps only the refresh token', () async {
    final posts = <Map<String, String>>[];
    final opened = <Uri>[];
    final storage = MemorySecureStorage();
    final auth = _auth(client: _google(posts: posts), browser: _browser(opened: opened), storage: storage);

    final account = await auth.connect();

    expect(account.id, 'user-1');
    expect(account.email, 'person@example.com');
    final page = opened.single.queryParameters;
    expect(page['code_challenge_method'], 'S256');
    expect(page['access_type'], 'offline');
    expect(page['scope'], contains(_scope));
    expect(Uri.parse(page['redirect_uri']!).host, '127.0.0.1');
    final exchange = posts.single;
    expect(exchange['grant_type'], 'authorization_code');
    expect(exchange['code'], 'the-code');
    expect(exchange['redirect_uri'], page['redirect_uri']);
    // The verifier is the one the challenge was made from.
    expect(page['code_challenge'], base64Url.encode(sha256Bytes(exchange['code_verifier']!)).replaceAll('=', ''));
    final saved = jsonDecode(storage.values.values.single) as Map<String, dynamic>;
    expect(saved, {'id': 'user-1', 'email': 'person@example.com', 'refreshToken': 'refresh-1'});
    expect(await auth.accessToken(), 'first');
  });

  test('a later launch finds the account without opening anything and renews its token', () async {
    final storage = MemorySecureStorage();
    await _auth(client: _google(), browser: _browser(), storage: storage).connect();

    final posts = <Map<String, String>>[];
    final later = _auth(client: _google(posts: posts), browser: (_) async => fail('no browser on restore'), storage: storage);
    final account = await later.restore();

    expect(account?.email, 'person@example.com');
    expect(await later.accessToken(), 'renewed');
    expect(posts.single['grant_type'], 'refresh_token');
    expect(posts.single['refresh_token'], 'refresh-1');
  });

  test('a token is renewed a minute before it runs out', () async {
    var now = DateTime(2026, 12, 7, 12);
    final auth = _auth(client: _google(), browser: _browser(), now: () => now);
    await auth.connect();
    now = now.add(const Duration(minutes: 58));
    expect(await auth.accessToken(), 'first');
    now = now.add(const Duration(minutes: 1, seconds: 1));
    expect(await auth.accessToken(), 'renewed');
  });

  test('revoked access forgets the saved sign-in', () async {
    final storage = MemorySecureStorage();
    await _auth(client: _google(), browser: _browser(), storage: storage).connect();
    final later = _auth(client: _google(revoked: true), browser: _browser(), storage: storage);
    await later.restore();

    await expectLater(later.accessToken(), throwsA(isA<DesktopSignInError>().having((error) => error.reason, 'reason', 'invalid_grant')));
    expect(storage.values, isEmpty);
    expect(await later.restore(), isNull);
  });

  test('a callback with another state is turned down', () async {
    final storage = MemorySecureStorage();
    final auth = _auth(client: _google(), browser: _browser(state: 'forged'), storage: storage);
    await expectLater(auth.connect(), throwsA(isA<DesktopSignInError>()));
    expect(storage.values, isEmpty);
  });

  test('declining on Google\'s page, or never coming back, is a cancel', () async {
    await expectLater(_auth(client: _google(), browser: _browser(error: 'access_denied')).connect(), throwsA(isA<DesktopSignInCancelled>()));
    final waiting = DesktopGoogleAuth(
      clientID: 'id', clientSecret: 'secret', scopes: const [_scope], storage: MemorySecureStorage(), client: _google(),
      openBrowser: (_) async => true, timeout: const Duration(milliseconds: 50),
    );
    await expectLater(waiting.connect(), throwsA(isA<DesktopSignInCancelled>()));
    await expectLater(_auth(client: _google(), browser: (_) async => false).connect(), throwsA(isA<DesktopSignInCancelled>()));
  });

  test('Drive access left unticked on the consent page is an error, not a sign-in', () async {
    final storage = MemorySecureStorage();
    await expectLater(_auth(client: _google(scope: 'openid email'), browser: _browser(), storage: storage).connect(), throwsA(isA<DesktopSignInError>()));
    expect(storage.values, isEmpty);
  });

  test('disconnecting forgets the sign-in and asks Google to revoke it', () async {
    final revoked = <String>[];
    final storage = MemorySecureStorage();
    final auth = _auth(client: _google(revokes: revoked), browser: _browser(), storage: storage);
    await auth.connect();
    await auth.disconnect();
    expect(revoked, ['refresh-1']);
    expect(storage.values, isEmpty);
    await expectLater(auth.accessToken(), throwsA(isA<DesktopSignInError>()));
  });
}

List<int> sha256Bytes(String value) => sha256.convert(ascii.encode(value)).bytes;
