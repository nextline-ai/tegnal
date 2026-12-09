import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../support/secure_secret_store.dart';

/// The Google account a computer signed in with, and its Drive access.
class DesktopGoogleAccount {
  const DesktopGoogleAccount({required this.id, required this.email});
  final String id;
  final String email;
}

/// The person closed the sign-in, let it run out, or the browser could not be opened. Nothing changed.
class DesktopSignInCancelled implements Exception {
  const DesktopSignInCancelled(this.reason);
  final String reason;
  @override
  String toString() => 'DesktopSignInCancelled($reason)';
}

/// Google refused the sign-in or the saved access (revoked, expired, wrong client). Carries only Google's error code.
class DesktopSignInError implements Exception {
  const DesktopSignInError(this.reason);
  final String reason;
  @override
  String toString() => 'DesktopSignInError($reason)';
}

/// Google sign-in for Windows and Linux, which have no Google Sign-In SDK: Google's flow for installed apps. The system
/// browser opens Google's consent page, Google sends the code back to a one-time server on 127.0.0.1 (a random port),
/// and PKCE (S256) plus a random state make sure the code is ours. The refresh token and the account's id and email are
/// kept in the computer's own secure storage (a DPAPI-encrypted file on Windows, the keyring on Linux); access tokens stay in
/// memory and are renewed shortly before they run out. Uses the "Desktop app" OAuth client, whose secret Google
/// distributes with the app (`docs/android/google-drive-setup.md`).
class DesktopGoogleAuth {
  DesktopGoogleAuth({
    String? clientID,
    String? clientSecret,
    required this.scopes,
    SecureStorage? storage,
    http.Client? client,
    Future<bool> Function(Uri)? openBrowser,
    DateTime Function()? now,
    this.timeout = const Duration(minutes: 3),
  }) : clientID = clientID ?? const String.fromEnvironment('GOOGLE_DESKTOP_CLIENT_ID'),
       _clientSecret = clientSecret ?? const String.fromEnvironment('GOOGLE_DESKTOP_CLIENT_SECRET'),
       _storage = storage ?? KeystoreStorage(),
       _client = client ?? http.Client(),
       _openBrowser = openBrowser ?? _launch,
       _now = now ?? DateTime.now;

  final String clientID;
  final String _clientSecret;
  /// The Drive scopes asked for besides the account's id and email.
  final List<String> scopes;
  final SecureStorage _storage;
  final http.Client _client;
  final Future<bool> Function(Uri) _openBrowser;
  final DateTime Function() _now;

  /// How long the browser has to send the code back.
  final Duration timeout;

  static const _authorize = 'https://accounts.google.com/o/oauth2/v2/auth';
  static const _tokenEndpoint = 'https://oauth2.googleapis.com/token';
  static const _revoke = 'https://oauth2.googleapis.com/revoke';
  static const _userInfo = 'https://openidconnect.googleapis.com/v1/userinfo';

  /// The secure-storage entry; it carries the client so another build's client never reuses a token it cannot refresh.
  String get _key => 'tegnal.drive.desktop.${sha256.convert(utf8.encode(clientID)).toString().substring(0, 16)}';

  bool get isConfigured => clientID.isNotEmpty && _clientSecret.isNotEmpty;

  DesktopGoogleAccount? _account;
  String? _refreshToken;
  String? _accessToken;
  DateTime? _expiry;
  Future<String>? _refreshing;
  Completer<String>? _waiting;

  /// The account signed in before, from secure storage, without opening anything. Null when there is none.
  Future<DesktopGoogleAccount?> restore() async {
    if (!isConfigured) return null;
    if (_account != null) return _account;
    final Map<String, String> all;
    try {
      all = await _storage.readAll().timeout(const Duration(seconds: 5));
    } on Object {
      return null;
    }
    final raw = all[_key];
    if (raw == null) return null;
    try {
      final record = jsonDecode(raw) as Map<String, dynamic>;
      final id = record['id'], email = record['email'], refresh = record['refreshToken'];
      if (id is! String || email is! String || refresh is! String || id.isEmpty || refresh.isEmpty) throw const FormatException();
      _refreshToken = refresh;
      return _account = DesktopGoogleAccount(id: id, email: email);
    } on Object {
      await _forget();
      return null;
    }
  }

  /// Opens Google's sign-in in the browser and waits for it to come back.
  Future<DesktopGoogleAccount> connect() async {
    if (!isConfigured) throw const DesktopSignInError('not_configured');
    _stop('replaced');
    final state = _random();
    final verifier = _random();
    final challenge = base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirect = 'http://127.0.0.1:${server.port}/oauth2callback';
    final waiting = _waiting = Completer<String>();
    // It may end (cancelled) before the browser opens and anyone waits on it.
    waiting.future.ignore();
    server.listen((request) async {
      if (request.uri.path != '/oauth2callback') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close().catchError((Object _) {});
        return;
      }
      final query = request.uri.queryParameters;
      final error = query['error'];
      final code = query['code'];
      final valid = error == null && code != null && code.isNotEmpty && _same(query['state'] ?? '', state);
      request.response
        ..statusCode = valid ? HttpStatus.ok : HttpStatus.badRequest
        ..headers.contentType = ContentType.html
        ..headers.set('Cache-Control', 'no-store')
        ..write(_page(valid));
      await request.response.close().catchError((Object _) {});
      if (waiting.isCompleted) return;
      if (valid) {
        waiting.complete(code);
      } else if (error == 'access_denied') {
        waiting.completeError(const DesktopSignInCancelled('access_denied'));
      } else {
        waiting.completeError(DesktopSignInError(error ?? 'state_mismatch'));
      }
    }, onError: (Object _) {});
    try {
      final page = Uri.parse(_authorize).replace(queryParameters: {
        'client_id': clientID,
        'redirect_uri': redirect,
        'response_type': 'code',
        'scope': ['openid', 'email', ...scopes].join(' '),
        'state': state,
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'access_type': 'offline',
        'prompt': 'consent select_account',
      });
      if (!await _openBrowser(page)) throw const DesktopSignInCancelled('no_browser');
      final code = await waiting.future.timeout(timeout, onTimeout: () => throw const DesktopSignInCancelled('timeout'));
      final tokens = await _post({
        'client_id': clientID,
        'client_secret': _clientSecret,
        'code': code,
        'code_verifier': verifier,
        'redirect_uri': redirect,
        'grant_type': 'authorization_code',
      });
      final refresh = tokens['refresh_token'];
      if (refresh is! String || refresh.isEmpty) throw const DesktopSignInError('no_refresh_token');
      final granted = tokens['scope'];
      if (granted is String && !scopes.every(granted.split(' ').contains)) throw const DesktopSignInError('scope_not_granted');
      final access = _accept(tokens);
      final profile = await _get(_userInfo, access);
      final id = profile['sub'], email = profile['email'];
      if (id is! String || id.isEmpty || email is! String) throw const DesktopSignInError('no_account');
      final account = DesktopGoogleAccount(id: id, email: email);
      await _storage.write(_key, jsonEncode({'id': id, 'email': email, 'refreshToken': refresh}));
      _refreshToken = refresh;
      return _account = account;
    } finally {
      if (identical(_waiting, waiting)) _waiting = null;
      await server.close(force: true);
    }
  }

  /// Stops a sign-in that is waiting on the browser.
  void cancel() => _stop('cancelled');

  void _stop(String reason) {
    final waiting = _waiting;
    if (waiting != null && !waiting.isCompleted) waiting.completeError(DesktopSignInCancelled(reason));
  }

  /// An access token for Drive, renewed when it has less than a minute left. Throws [DesktopSignInError] when the access
  /// was revoked or expired (the saved sign-in is then forgotten).
  Future<String> accessToken() async {
    final token = _accessToken, expiry = _expiry;
    if (token != null && expiry != null && _now().isBefore(expiry.subtract(const Duration(minutes: 1)))) return token;
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  /// Drops a token Drive turned down, so the next [accessToken] asks Google again.
  void invalidate(String token) {
    if (_accessToken == token) {
      _accessToken = null;
      _expiry = null;
    }
  }

  /// Signs out here and asks Google to revoke the access (best effort: an offline computer only signs out).
  Future<void> disconnect() async {
    final refresh = _refreshToken;
    _stop('disconnected');
    await _forget();
    if (refresh == null) return;
    try {
      await _client.post(Uri.parse(_revoke), body: {'token': refresh}).timeout(const Duration(seconds: 10));
    } on Object {
      // The access can also be removed from the Google account's connected apps.
    }
  }

  Future<String> _refresh() async {
    final refresh = _refreshToken;
    if (refresh == null) throw const DesktopSignInError('signed_out');
    try {
      return _accept(await _post({'client_id': clientID, 'client_secret': _clientSecret, 'refresh_token': refresh, 'grant_type': 'refresh_token'}));
    } on DesktopSignInError catch (error) {
      if (error.reason == 'invalid_grant') await _forget();
      rethrow;
    }
  }

  String _accept(Map<String, dynamic> tokens) {
    final token = tokens['access_token'];
    final seconds = tokens['expires_in'];
    if (token is! String || token.isEmpty) throw const DesktopSignInError('no_access_token');
    _accessToken = token;
    _expiry = _now().add(Duration(seconds: seconds is num && seconds > 0 ? seconds.toInt() : 3600));
    return token;
  }

  Future<void> _forget() async {
    _account = null;
    _refreshToken = null;
    _accessToken = null;
    _expiry = null;
    try {
      await _storage.delete(_key).timeout(const Duration(seconds: 5));
    } on Object {
      // A keyring that cannot be reached keeps nothing usable without the token anyway.
    }
  }

  Future<Map<String, dynamic>> _post(Map<String, String> body) async {
    final response = await _client.post(Uri.parse(_tokenEndpoint), body: body).timeout(const Duration(seconds: 25));
    return _decode(response);
  }

  Future<Map<String, dynamic>> _get(String url, String token) async {
    final response = await _client.get(Uri.parse(url), headers: {'Authorization': 'Bearer $token'}).timeout(const Duration(seconds: 25));
    return _decode(response);
  }

  /// Google's answer as JSON; on failure only its `error` code is kept, never a token or a body.
  static Map<String, dynamic> _decode(http.Response response) {
    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) json = decoded;
    } on FormatException {
      json = null;
    }
    if (response.statusCode >= 200 && response.statusCode < 300 && json != null) return json;
    final error = json?['error'];
    throw DesktopSignInError(error is String ? error : 'http_${response.statusCode}');
  }

  static Future<bool> _launch(Uri url) async {
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } on Object {
      return false;
    }
  }

  static String _random() {
    final random = Random.secure();
    return base64Url.encode(List<int>.generate(32, (_) => random.nextInt(256))).replaceAll('=', '');
  }

  static bool _same(String a, String b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var index = 0; index < a.length; index++) {
      difference |= a.codeUnitAt(index) ^ b.codeUnitAt(index);
    }
    return difference == 0;
  }

  /// The page the browser shows once Google sends it back. English, Korean and Japanese side by side, since the browser
  /// page has no way to know the app's language.
  static String _page(bool received) {
    final lines = received
        ? ['You are signed in. Return to TEGNAL.', '로그인되었습니다. TEGNAL로 돌아가세요.', 'ログインしました。TEGNALに戻ってください。']
        : ['Sign-in could not be completed. Return to TEGNAL and try again.', '로그인을 마치지 못했습니다. TEGNAL로 돌아가 다시 시도하세요.', 'ログインを完了できませんでした。TEGNALに戻ってもう一度お試しください。'];
    final body = lines.map((line) => '<p>${const HtmlEscape().convert(line)}</p>').join();
    return '<!doctype html><meta charset="utf-8"><title>TEGNAL</title>'
        '<body style="font-family:system-ui,sans-serif;text-align:center;padding-top:20vh">$body</body>';
  }
}
