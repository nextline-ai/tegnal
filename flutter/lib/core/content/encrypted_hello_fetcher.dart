import 'dart:async';

import 'package:flutter/services.dart';

import '../support/network_bypass.dart' show SiteCooldown;
import '../support/perf_trace.dart';
import '../support/preferences.dart';
import 'content_errors.dart';
import 'content_transport.dart';

/// [HttpFetcher] on Android's own Chromium network stack, which encrypts the server name
/// (ECH) for sites that publish ECH keys in DNS. A network that resets connections by
/// server name lets these through, so a site reached once through a VPN keeps working
/// without one. Android 14 and later; elsewhere [available] is false.
class EncryptedHelloFetcher implements HttpFetcher {
  EncryptedHelloFetcher([MethodChannel? channel]) : _channel = channel ?? const MethodChannel('work.nextline.tegnal/ech');

  final MethodChannel _channel;
  bool? _available;

  Future<bool> get available async {
    final known = _available;
    if (known != null) return known;
    try {
      return _available = await _channel.invokeMethod<bool>('available') ?? false;
    } on Object {
      return _available = false;
    }
  }

  @override
  Future<HttpReply> send(HttpExchange request) async {
    if (!await available) throw const NetworkError(NetworkErrorCode.secureConnectionFailed);
    final Map<Object?, Object?>? reply;
    try {
      reply = await _channel.invokeMapMethod<Object?, Object?>('fetch', {
        'url': request.url.toString(),
        'method': request.method,
        'headers': request.headers,
        'body': request.body == null ? null : Uint8List.fromList(request.body!),
        // The transport bounds the body; the native side only needs a ceiling.
        'limit': 128 * 1024 * 1024,
        'timeoutMs': request.timeout.inMilliseconds,
      });
    } on PlatformException catch (error) {
      throw switch (error.code) {
        'timeout' => const NetworkError(NetworkErrorCode.timedOut),
        'cannotFindHost' => const NetworkError(NetworkErrorCode.cannotFindHost),
        'notConnected' => const NetworkError(NetworkErrorCode.notConnectedToInternet),
        'cannotConnect' => const NetworkError(NetworkErrorCode.cannotConnectToHost),
        'tooLarge' => ContentError.tooLarge,
        'secureConnection' => const NetworkError(NetworkErrorCode.secureConnectionFailed),
        _ => const NetworkError(NetworkErrorCode.networkConnectionLost),
      };
    } on MissingPluginException {
      _available = false;
      throw const NetworkError(NetworkErrorCode.secureConnectionFailed);
    }
    if (reply == null) throw const NetworkError(NetworkErrorCode.cannotParseResponse);
    final headers = <String, List<String>>{
      for (final MapEntry(:key, :value) in ((reply['headers'] as Map?) ?? const {}).entries)
        if (key is String && value is List) key: [for (final item in value) '$item'],
    };
    final body = reply['body'] is Uint8List ? reply['body'] as Uint8List : Uint8List(0);
    return HttpReply(statusCode: (reply['status'] as num?)?.toInt() ?? 0, headers: headers, body: Stream.value(body));
  }
}

/// Sends through [primary] and, when a host's connection is cut during the handshake, retries
/// through [fallback]. Hosts that needed the fallback skip [primary] for a while, across launches,
/// so a filtered site costs one failed connection rather than one per request.
class FilteredNetworkFetcher implements HttpFetcher {
  FilteredNetworkFetcher({required this.primary, required this.fallback, this.preferences, this.memory = const Duration(days: 7)}) : _hosts = _FilteredHosts();

  /// Another pair of routes over the same remembered hosts: each viewing mode has its own split
  /// route (its own Strong Network Security switch), and a website filtered for one is filtered for all.
  FilteredNetworkFetcher.sharing(FilteredNetworkFetcher other, {required this.primary, required this.fallback})
    : preferences = other.preferences,
      memory = other.memory,
      _hosts = other._hosts;

  /// The app's own routed fetcher, set at launch, for Reset Website Routes and Try Again. Every
  /// mode's fetcher shares its remembered hosts.
  static FilteredNetworkFetcher? routed;

  final HttpFetcher primary;
  final HttpFetcher fallback;

  /// Where filtered hosts are remembered; null keeps them in memory only.
  final Preferences? preferences;
  final Duration memory;

  static const _key = 'network.filteredHosts';
  final _FilteredHosts _hosts;
  Map<String, DateTime> get _until => _hosts.until;

  /// A connection reset or a failed handshake is what name filtering looks like; a refused
  /// connection or a missing host is not, and stays the primary route's answer.
  static bool isFiltered(Object error) =>
      error is NetworkError &&
      const [NetworkErrorCode.secureConnectionFailed, NetworkErrorCode.networkConnectionLost, NetworkErrorCode.timedOut].contains(error.code);

  /// For measuring on a network that filters nothing: builds made with `--dart-define=TEGNAL_FILTERED=true`
  /// send every request by the fallback route.
  static const _forced = bool.fromEnvironment('TEGNAL_FILTERED');

  bool prefersFallback(String host, {DateTime? now}) {
    // Only the first step is skipped: the routes after it keep their own order.
    if (_forced && fallback is FilteredNetworkFetcher) return true;
    _load();
    final until = _until[host.toLowerCase()];
    return until != null && until.isAfter(now ?? DateTime.now());
  }

  void _remember(String host, {DateTime? now}) {
    _load();
    _until[host.toLowerCase()] = (now ?? DateTime.now()).add(memory);
    preferences?.set(_key, [for (final MapEntry(:key, :value) in _until.entries) '$key ${value.millisecondsSinceEpoch}']);
  }

  void _forget(String host) {
    _load();
    if (_until.remove(host.toLowerCase()) == null) return;
    preferences?.set(_key, [for (final MapEntry(:key, :value) in _until.entries) '$key ${value.millisecondsSinceEpoch}']);
  }

  /// Every host of a website goes back to the plain route; one still filtered finds the other again.
  void forgetSite(String site) {
    _load();
    final before = _until.length;
    final lower = site.toLowerCase();
    _until.removeWhere((host, _) => host == lower || host.endsWith('.$lower'));
    if (_until.length != before) _store();
  }

  /// Every website goes back to its plain route; one that still needs the other route finds it again.
  void forgetAll() {
    _load();
    _until.clear();
    preferences?.remove(_key);
  }

  void _store() => preferences?.set(_key, [for (final MapEntry(:key, :value) in _until.entries) '$key ${value.millisecondsSinceEpoch}']);

  void _load() {
    if (_hosts.loaded) return;
    _hosts.loaded = true;
    final stored = preferences?.object(_key);
    if (stored is! List) return;
    for (final line in stored.whereType<String>()) {
      final parts = line.split(' ');
      final millis = parts.length == 2 ? int.tryParse(parts[1]) : null;
      if (millis != null) _until[parts[0]] = DateTime.fromMillisecondsSinceEpoch(millis);
    }
  }

  @override
  Future<HttpReply> send(HttpExchange request) async {
    final host = request.url.host;
    HttpReply reply;
    var viaFallback = true;
    if (prefersFallback(host)) {
      try {
        reply = await PerfTrace.span('http ech ${request.url.host}${request.url.path}', () => fallback.send(request));
      } catch (error) {
        // The filter may have been lifted, or the site dropped ECH: try the plain route once more.
        if (!isFiltered(error)) rethrow;
        _forget(host);
        reply = await primary.send(request);
        viaFallback = false;
      }
    } else {
      try {
        reply = await primary.send(request);
        viaFallback = false;
      } catch (error) {
        if (!isFiltered(error)) rethrow;
        final answer = await PerfTrace.span('http ech ${request.url.host}${request.url.path}', () => fallback.send(request));
        _remember(host);
        return answer;
      }
    }
    if (SiteCooldown.refusal(reply.statusCode, reply.headers) == null) return reply;
    // Refused (too many requests, a block page). A block often holds one route only: the other is
    // asked once, and the one that answers is kept from then on.
    try {
      final second = await (viaFallback ? primary : fallback).send(request);
      if (SiteCooldown.refusal(second.statusCode, second.headers) == null) {
        reply.abort?.call();
        if (viaFallback) {
          _forget(host);
        } else {
          _remember(host);
        }
        return second;
      }
      second.abort?.call();
    } on Object {
      // The other route has no answer either; the refusal stands.
    }
    return reply;
  }
}

/// The hosts that needed the fallback, and until when; shared by fetchers made with `sharing`.
class _FilteredHosts {
  final until = <String, DateTime>{};
  var loaded = false;
}
