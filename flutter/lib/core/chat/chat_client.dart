import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:http/http.dart' as http;

import '../content/site_account.dart' show SecretStore;
import 'chat_models.dart';
import 'chat_sse.dart';

// MARK: - Where the server is

abstract final class ChatEndpoint {
  static final production = Uri.parse('https://chat.nextline.work');

  /// `--dart-define=TEGNAL_CHAT_BASE=http://10.0.2.2:8787` points a debug build at `wrangler dev`; a release build always
  /// uses the real server.
  static const _override = String.fromEnvironment('TEGNAL_CHAT_BASE');

  static Uri get base {
    if (!kReleaseMode && _override.isNotEmpty) {
      final url = Uri.tryParse(_override);
      if (url != null && (url.scheme == 'http' || url.scheme == 'https')) return url;
    }
    return production;
  }
}

// MARK: - Transport

class ChatHttpRequest {
  ChatHttpRequest({required this.method, required this.url, this.headers = const {}, this.body, this.timeout = const Duration(seconds: 20)});
  final String method;
  final Uri url;
  final Map<String, String> headers;
  final List<int>? body;
  final Duration timeout;
}

/// The network seam: `package:http` in the app, canned answers in tests and fixtures. [stream] hands over the response
/// head and then its body as raw bytes, in whatever pieces they arrive.
abstract interface class ChatTransport {
  Future<(int status, List<int> body)> data(ChatHttpRequest request);
  Future<(int status, Stream<List<int>> body)> stream(ChatHttpRequest request);
}

class HttpChatTransport implements ChatTransport {
  HttpChatTransport([this._client]);
  final http.Client? _client;

  http.Request _request(ChatHttpRequest request) {
    final value = http.Request(request.method, request.url)..headers.addAll(request.headers);
    if (request.body case final body?) value.bodyBytes = body;
    return value;
  }

  @override
  Future<(int, List<int>)> data(ChatHttpRequest request) async {
    final client = _client ?? http.Client();
    try {
      final response = await client.send(_request(request)).timeout(request.timeout);
      final body = await response.stream.toBytes().timeout(request.timeout);
      return (response.statusCode, body as List<int>);
    } finally {
      if (_client == null) client.close();
    }
  }

  @override
  Future<(int, Stream<List<int>>)> stream(ChatHttpRequest request) async {
    final client = _client ?? http.Client();
    try {
      final response = await client.send(_request(request)).timeout(request.timeout);
      // The body as it arrives, never split into lines here: blank lines end SSE events. Stopping early closes the
      // connection.
      late final StreamController<List<int>> body;
      StreamSubscription<List<int>>? source;
      void close() {
        if (_client == null) client.close();
      }

      body = StreamController<List<int>>(
        onListen: () => source = response.stream
            .timeout(request.timeout)
            .listen(
              body.add,
              onError: body.addError,
              onDone: () {
                close();
                body.close();
              },
            ),
        onCancel: () async {
          await source?.cancel();
          close();
        },
      );
      return (response.statusCode, body.stream);
    } on Object {
      if (_client == null) client.close();
      rethrow;
    }
  }
}

/// Network failures read as offline; [ChatError]s pass through.
ChatError _offline(Object error) => error is ChatError ? error : ChatError.offline;
bool _isNetwork(Object error) =>
    error is SocketException || error is http.ClientException || error is TimeoutException || error is HandshakeException || error is HttpException;

// MARK: - Client (§3)

/// What a code was (§9.2): a tier code (the device's tier changed) or a coupon (bonus credits).
enum ChatCodeKind { tier, coupon }

/// `POST /v1/redeem` (§9.2). `kind` says what the code was: `tier` (the device's tier changed to [tier]) or `coupon`
/// ([granted] bonus credits and/or [pages] AI translation pages). Without a code both are null.
class ChatRegistration {
  const ChatRegistration({
    required this.token,
    required this.unlocked,
    this.tier = '',
    this.kind,
    this.granted,
    this.pages,
    this.credits,
    this.expiresAt,
  });
  final String token;
  final bool unlocked;
  final String tier;
  final ChatCodeKind? kind;
  final int? granted;

  /// An event code's AI translation pages, spent before the daily ones (2026-12-06 (e)).
  final int? pages;
  final ChatCredits? credits;

  /// A coupon's bonus: when this grant runs out (§10.2).
  final DateTime? expiresAt;

  @override
  bool operator ==(Object other) =>
      other is ChatRegistration &&
      other.token == token &&
      other.unlocked == unlocked &&
      other.tier == tier &&
      other.kind == kind &&
      other.granted == granted &&
      other.pages == pages &&
      other.credits == credits &&
      other.expiresAt == expiresAt;
  @override
  int get hashCode => Object.hash(token, unlocked, tier, kind, granted, pages, credits, expiresAt);
  @override
  String toString() => 'ChatRegistration($unlocked, $tier, $kind, $granted, $pages, $credits, $expiresAt)';
}

class ChatClient {
  ChatClient({Uri? base, ChatTransport? transport}) : base = base ?? ChatEndpoint.base, transport = transport ?? HttpChatTransport();
  final Uri base;
  final ChatTransport transport;

  Uri _url(String path) => base.resolve(path);

  /// The installed build (Android's `versionCode`), set when the app starts.
  static int build = 0;

  /// `X-Tegnal-Client` on every request (§10.3): the platform and build, for the dashboard.
  static String get clientTag => 'android/$build';

  /// `POST /v1/redeem`. Without a code it registers this device (safe bots); with one it is a tier code (switches the
  /// device's tier, opening the tester bots) or a coupon (bonus credits, once). Calling it again without a code gives
  /// the same answer.
  Future<ChatRegistration> redeem({required String device, String? code}) async {
    final data = await _send(
      ChatHttpRequest(
        method: 'POST',
        url: _url('v1/redeem'),
        headers: {'X-Tegnal-Client': clientTag, ..._json},
        body: utf8.encode(jsonEncode({'device': device, 'code': ?code})),
      ),
    );
    final answer = _decode(data);
    if (answer is! Map || answer['token'] is! String || (answer['token'] as String).isEmpty) throw ChatError.server(200);
    final tier = answer['tier'], granted = answer['granted'], pages = answer['pages'], expires = answer['expiresAt'];
    int? whole(Object? n) => n is int ? n : (n is double && n == n.roundToDouble() ? n.toInt() : null);
    return ChatRegistration(
      token: answer['token'] as String,
      unlocked: answer['unlocked'] == true,
      tier: tier is String ? tier : '',
      kind: ChatCodeKind.values.where((kind) => kind.name == answer['kind']).firstOrNull,
      granted: whole(granted),
      pages: whole(pages),
      credits: ChatCredits.parse(answer['credits']),
      expiresAt: ChatDate.parse(expires),
    );
  }

  /// `GET /v1/bots`.
  Future<ChatBotList> bots({required String token}) async {
    final data = await _send(
      ChatHttpRequest(
        method: 'GET',
        url: _url('v1/bots'),
        headers: {'X-Tegnal-Client': clientTag, 'Authorization': 'Bearer $token', 'Accept': 'application/json'},
      ),
    );
    return ChatBotList.parse(_decode(data)) ?? (throw ChatError.server(200));
  }

  /// `POST /v1/compact` (§12): the new summary and the credits left after it. Any failure throws; the caller stays quiet.
  Future<({String text, ChatCredits? credits})> compact({required String token, required ChatCompactRequest request}) async {
    final data = await _send(
      ChatHttpRequest(
        method: 'POST',
        url: _url('v1/compact'),
        headers: {'X-Tegnal-Client': clientTag, 'Authorization': 'Bearer $token', ..._json},
        body: request.encode(),
        timeout: const Duration(seconds: 90),
      ),
    );
    final answer = _decode(data);
    final summary = answer is Map ? answer['summary'] : null;
    final text = summary is Map && summary['text'] is String ? (summary['text'] as String).trim() : '';
    if (text.isEmpty) throw ChatError.server(200);
    return (text: text.characters.take(ChatSummary.maximumText).toString(), credits: ChatCredits.parse((answer as Map)['credits']));
  }

  /// `POST /v1/chat`: the answer's events as they arrive. HTTP errors and `error` events end it with a [ChatError];
  /// cancelling the subscription stops the request.
  Stream<ChatEvent> chat({required String token, required ChatWireRequest request}) {
    StreamSubscription<List<int>>? body;
    var cancelled = false;
    late final StreamController<ChatEvent> output;
    void fail(Object error) {
      if (cancelled || output.isClosed) return;
      output.addError(error is ChatError ? error : (_isNetwork(error) ? ChatError.offline : ChatError.upstream));
      output.close();
    }

    Future<void> start() async {
      final int status;
      final Stream<List<int>> pieces;
      try {
        (status, pieces) = await transport.stream(
          ChatHttpRequest(
            method: 'POST',
            url: _url('v1/chat'),
            headers: {'X-Tegnal-Client': clientTag, 'Authorization': 'Bearer $token', 'Content-Type': 'application/json', 'Accept': 'text/event-stream'},
            body: request.encode(),
            timeout: const Duration(seconds: 90),
          ),
        );
      } on Object catch (error) {
        return fail(error);
      }
      if (cancelled) {
        pieces.listen(null).cancel().ignore();
        return;
      }
      if (status != 200) {
        final data = <int>[];
        body = pieces.listen(
          (piece) {
            data.addAll(piece);
            if (data.length > 16 * 1024) body?.cancel().ignore();
          },
          onError: (Object _) => fail(_statusError(data, status)),
          onDone: () => fail(_statusError(data, status)),
          cancelOnError: true,
        );
        return;
      }
      final parser = ChatSSEParser();
      body = pieces.listen(
        (piece) {
          for (final raw in parser.feed(piece)) {
            if (cancelled || output.isClosed) return;
            final event = ChatEvent.from(raw);
            if (event == null) continue;
            if (event is ChatErrorEvent) {
              body?.cancel().ignore();
              return fail(ChatError.from(code: event.code, status: 200));
            }
            output.add(event);
            if (event is ChatDoneEvent) {
              body?.cancel().ignore();
              output.close();
              return;
            }
          }
        },
        onError: fail,
        // The body ended without `done`: the reply was cut off.
        onDone: () => fail(ChatError.upstream),
        cancelOnError: true,
      );
    }

    output = StreamController<ChatEvent>(
      onListen: () => start(),
      onCancel: () async {
        // Stop: the request ends here, so the rest of the answer is not read.
        cancelled = true;
        await body?.cancel();
      },
    );
    return output.stream;
  }

  /// A failed chat request's error; a wrong code there means a tester bot on a device without the code.
  static ChatError _statusError(List<int> data, int status) {
    final error = ChatClient.error(data, status);
    return error == ChatError.badCode ? ChatError.needsCode : error;
  }

  static const _json = {'Content-Type': 'application/json', 'Accept': 'application/json'};

  Future<List<int>> _send(ChatHttpRequest request) async {
    final int status;
    final List<int> data;
    try {
      (status, data) = await transport.data(request);
    } on Object catch (error) {
      throw _isNetwork(error) ? ChatError.offline : _offline(error);
    }
    if (status != 200) throw ChatClient.error(data, status);
    return data;
  }

  static Object? _decode(List<int> data) {
    try {
      return jsonDecode(utf8.decode(data));
    } on FormatException {
      return null;
    }
  }

  /// `{"error": "<code>"}` with its HTTP status.
  static ChatError error(List<int> data, int status) {
    final body = _decode(data.sublist(0, math.min(data.length, 16 * 1024)));
    final code = body is Map ? body['error'] : null;
    return ChatError.from(code: code is String ? code : null, status: status);
  }
}

// MARK: - Device id and token

/// The device id (a UUID made once) and the token the server gave it. Never in preferences, backups, sync or logs.
abstract interface class ChatCredentials {
  String get device;
  String? get token;
  set token(String? value);
}

/// In the app's secure storage (the Android Keystore through `SecureSecretStore`, where website sign-ins live).
class SecretChatCredentials implements ChatCredentials {
  SecretChatCredentials(this.store);
  final SecretStore store;
  static final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');

  @override
  String get device {
    final value = store.read('chat.device');
    if (value != null && _uuid.hasMatch(value)) return value;
    final made = _randomUUID();
    store.write('chat.device', made);
    return made;
  }

  @override
  String? get token {
    final value = store.read('chat.token');
    return value == null || value.isEmpty ? null : value;
  }

  @override
  set token(String? value) => store.write('chat.token', value == null || value.isEmpty ? null : value);
}

/// For tests and fixtures.
class MemoryChatCredentials implements ChatCredentials {
  MemoryChatCredentials({String? device, this.token}) : device = device ?? _randomUUID();
  @override
  final String device;
  @override
  String? token;
}

/// A random (version 4) UUID in lower case.
String _randomUUID() {
  final random = math.Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0F) | 0x40;
  bytes[8] = (bytes[8] & 0x3F) | 0x80;
  final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
