import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../content/content_errors.dart';
import '../content/content_transport.dart';
import '../content/encrypted_hello_fetcher.dart' show FilteredNetworkFetcher;
import '../content/manga_urls.dart';
import '../content/site_account.dart' show SiteClearance;
import 'l10n.dart';
import 'privacy_settings.dart';

/// `NetworkBypass`: the app's own way past a network that cuts connections by the website name it
/// reads in the first packet. A small proxy inside the app sends that first packet (the TLS
/// ClientHello) in pieces, so the name never appears whole, and looks names up over encrypted DNS.
/// The website's certificate is still checked end to end; the proxy only moves bytes.
abstract final class NetworkBypass {
  static const key = 'network.bypass';
  static const _channel = MethodChannel('work.nextline.tegnal/privacy');
  static final proxy = HelloSplitProxy();

  static bool get isOn => ContentPreferences.defaults.boolean(key) ?? true;

  /// The proxy's port, or null while the bypass is off.
  static int? get port => isOn ? proxy.port : null;

  /// Starts or stops the proxy to match the stored choice, and points web pages at it: they have
  /// no second try of their own, so they always take the route.
  static Future<void> applyStored() async {
    // Off is not a choice while the bypass is on, so a stored Off becomes Auto.
    if (isOn && ContentPreferences.defaults.string(PrivacySettings.encryptedDNSKey) == EncryptedDNS.off.name) {
      ContentPreferences.defaults.set(PrivacySettings.encryptedDNSKey, EncryptedDNS.automatic.name);
    }
    if (isOn && !ContentPreferences.isIsolated) {
      await proxy.start();
    } else {
      await proxy.stop();
    }
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('webProxy', port);
    } on Object {
      // A WebView too old for a proxy of its own keeps the system's route.
    }
  }
}

/// How a ClientHello is cut.
enum HelloSplitMode {
  /// The same bytes in two TCP segments.
  segments,

  /// Two TLS records, each in its own segment, for filters that put segments back together.
  records,
}

/// `ClientHelloSplitter`: cuts a TLS ClientHello so the server name is never whole in one piece.
abstract final class ClientHelloSplitter {
  /// The length of the first TLS record in [bytes] with its header, or null when it is not a handshake record.
  static int? recordLength(List<int> bytes) {
    if (bytes.length < 5 || bytes[0] != 0x16 || bytes[1] != 0x03) return null;
    return 5 + (bytes[3] << 8 | bytes[4]);
  }

  /// Where the server name's bytes are in a ClientHello record, as (start, end).
  static (int, int)? serverNameRange(List<int> record) {
    if (record.length <= 44 || record[0] != 0x16 || record[5] != 0x01) return null;
    int? byte(int at) => at < record.length ? record[at] : null;
    int? short(int at) => at + 1 < record.length ? record[at] << 8 | record[at + 1] : null;
    var index = 43; // record header 5, handshake header 4, version 2, random 32
    final session = byte(index);
    if (session == null) return null;
    index += 1 + session;
    final ciphers = short(index);
    if (ciphers == null) return null;
    index += 2 + ciphers;
    final compression = byte(index);
    if (compression == null) return null;
    index += 1 + compression;
    final total = short(index);
    if (total == null) return null;
    index += 2;
    final end = index + total < record.length ? index + total : record.length;
    while (index + 4 <= end) {
      final type = short(index), length = short(index + 2);
      if (type == null || length == null) return null;
      index += 4;
      if (type == 0) {
        final name = short(index + 3);
        if (index + 5 > end || name == null || name == 0 || index + 5 + name > end) return null;
        return (index + 5, index + 5 + name);
      }
      index += length;
    }
    return null;
  }

  static List<Uint8List> pieces(List<int> record, HelloSplitMode mode) {
    if (record.length <= 7) return [Uint8List.fromList(record)];
    final name = serverNameRange(record);
    final cut = (name == null ? record.length ~/ 2 : name.$1 + (name.$2 - name.$1) ~/ 2).clamp(6, record.length - 1);
    if (mode == HelloSplitMode.segments || recordLength(record) != record.length) {
      return [Uint8List.fromList(record.sublist(0, cut)), Uint8List.fromList(record.sublist(cut))];
    }
    return [
      for (final part in [record.sublist(5, cut), record.sublist(cut)]) Uint8List.fromList([record[0], record[1], record[2], part.length >> 8, part.length & 0xFF, ...part]),
    ];
  }
}

/// One way to reach a website: how the hello is cut, and whether the name is looked up over encrypted DNS.
typedef HelloSplitAttempt = ({HelloSplitMode mode, bool encryptedDNS});

/// `HelloSplitProxy`: an HTTP CONNECT proxy on this device's loopback address, for this app's own connections only.
class HelloSplitProxy {
  HelloSplitProxy({this.patience = const Duration(seconds: 8), DnsOverHttps? resolver}) : _resolver = resolver; // ignore: prefer_initializing_formals

  /// Two records come first: filters seen in use put plain segments back together and still cut the connection.
  static const List<HelloSplitAttempt> attempts = [
    (mode: HelloSplitMode.records, encryptedDNS: true),
    (mode: HelloSplitMode.segments, encryptedDNS: true),
    (mode: HelloSplitMode.records, encryptedDNS: false),
  ];

  /// How long one attempt may take to connect and to answer.
  final Duration patience;
  final DnsOverHttps? _resolver;
  ServerSocket? _server;
  Future<void>? _starting;

  /// The attempt that last worked for a website.
  final _working = <String, int>{};

  /// For tests: each attempt a tunnel makes.
  void Function(String host, HelloSplitAttempt attempt)? onAttempt;

  int? get port => _server?.port;

  Future<void> start() => _starting ??= () async {
    try {
      final server = _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((client) => unawaited(_serve(client)), onError: (Object _) {});
    } on Object {
      _starting = null;
    }
  }();

  Future<void> stop() async {
    final server = _server;
    _server = null;
    _starting = null;
    await server?.close();
  }

  Future<void> _serve(Socket client) async {
    Socket? upstream;
    final incoming = StreamIterator<Uint8List>(client);
    var buffer = <int>[];
    Future<bool> more() async {
      if (!await incoming.moveNext()) return false;
      buffer.addAll(incoming.current);
      return true;
    }

    try {
      // The request: `CONNECT host:port`.
      int end;
      while ((end = _headerEnd(buffer)) < 0) {
        if (buffer.length > 8192 || !await more()) return;
      }
      final parts = latin1.decode(buffer.sublist(0, end)).split('\r\n').first.split(' ');
      buffer = buffer.sublist(end + 4);
      Future<void> refuse(String status) async {
        client.add(latin1.encode('HTTP/1.1 $status\r\nConnection: close\r\n\r\n'));
        await client.flush();
      }

      if (parts.length != 3 || parts[0] != 'CONNECT') return await refuse('405 Method Not Allowed');
      final colon = parts[1].lastIndexOf(':');
      final port = colon < 0 ? null : int.tryParse(parts[1].substring(colon + 1));
      if (port == null || port > 65535 || (port != 443 && port < 1024)) return await refuse('403 Forbidden');
      final host = parts[1].substring(0, colon).replaceAll(RegExp(r'[\[\]]'), '').toLowerCase();
      if (host.isEmpty) return await refuse('400 Bad Request');
      // The answer comes first: the hello only arrives after it, and the hello decides how to connect.
      client.add(latin1.encode('HTTP/1.1 200 Connection Established\r\n\r\n'));
      await client.flush();

      var hello = const <int>[];
      while (true) {
        if (buffer.length >= 5) {
          final length = ClientHelloSplitter.recordLength(buffer);
          // Not TLS: nothing to cut.
          if (length == null || length > 5 + 16384 + 2048) break;
          if (buffer.length >= length) {
            hello = buffer.sublist(0, length);
            buffer = buffer.sublist(length);
            break;
          }
        }
        if (!await more()) return;
      }

      final known = _working[host];
      final order = [?known, for (var index = 0; index < attempts.length; index++) if (index != known) index];
      StreamIterator<Uint8List>? answers;
      for (final index in order) {
        final attempt = attempts[index];
        onAttempt?.call(host, attempt);
        Socket? socket;
        try {
          socket = await _connect(host, port, attempt.encryptedDNS);
          if (socket == null) continue;
          for (final piece in [if (hello.isNotEmpty) ...ClientHelloSplitter.pieces(hello, attempt.mode), if (buffer.isNotEmpty) Uint8List.fromList(buffer)]) {
            socket.add(piece);
            // Each piece leaves as its own segment.
            await socket.flush();
          }
          final iterator = StreamIterator<Uint8List>(socket);
          // A filter answers the hello by cutting the connection; a website answers with its own hello.
          if (hello.isNotEmpty && !await iterator.moveNext().timeout(patience)) {
            socket.destroy();
            continue;
          }
          if (hello.isNotEmpty) {
            client.add(iterator.current);
            await client.flush();
            _working[host] = index;
          }
          upstream = socket;
          answers = iterator;
          break;
        } on Object {
          socket?.destroy();
        }
      }
      final website = upstream, replies = answers;
      if (website == null || replies == null) return;

      Future<void> forward(StreamIterator<Uint8List> from, Socket to) async {
        while (await from.moveNext()) {
          to.add(from.current);
          await to.flush();
        }
        await to.close();
      }

      // Both directions run until each side has said everything.
      await Future.wait([forward(incoming, website), forward(replies, client)]);
    } on Object {
      // A side that hangs up ends the tunnel.
    } finally {
      client.destroy();
      upstream?.destroy();
    }
  }

  static int _headerEnd(List<int> bytes) {
    for (var index = 0; index + 4 <= bytes.length; index++) {
      if (bytes[index] == 13 && bytes[index + 1] == 10 && bytes[index + 2] == 13 && bytes[index + 3] == 10) return index;
    }
    return -1;
  }

  Future<Socket?> _connect(String host, int port, bool encryptedDNS) async {
    Object target = host;
    if (encryptedDNS && InternetAddress.tryParse(host) == null) {
      // The person's own resolver when they chose one; otherwise the first on the list.
      final choice = EncryptedDNS.current.endpoint == null ? EncryptedDNS.cloudflare : EncryptedDNS.current;
      final address = await (_resolver ?? NetworkPrivacy.resolver).lookup(host, choice);
      if (address == null) return null;
      target = address;
    }
    final socket = await Socket.connect(target, port, timeout: patience);
    socket.setOption(SocketOption.tcpNoDelay, true);
    return socket;
  }
}

/// [HttpFetcher] through the split route. It answers as a cut connection while there is no route,
/// so the next route in line is tried.
class SplitHelloFetcher extends IoHttpFetcher {
  SplitHelloFetcher({int? Function()? port}) : _port = port ?? (() => NetworkBypass.port) {
    client.findProxy = (url) => 'PROXY 127.0.0.1:${_port()}';
  }

  final int? Function() _port;

  @override
  Future<HttpReply> send(HttpExchange request) {
    // A network with a proxy of its own is not filtered by the first packet.
    if (_port() == null || SystemProxy.current != null) throw const NetworkError(NetworkErrorCode.secureConnectionFailed);
    return super.send(request);
  }
}

/// Thrown without asking while a website is pausing picture requests.
class SiteRefusing implements Exception {
  const SiteRefusing(this.host, this.until);
  final String host;
  final DateTime until;

  String get errorDescription => L10n.text('network.cooldown.error');
  @override
  String toString() => errorDescription;
}

/// `SiteCooldown`: websites asked for pictures too fast, or refusing them for a while. Scrolling
/// through a long library asks one website for hundreds of pictures; a website behind a bot shield
/// answers that with "too many requests" or a block page, and asking on regardless only lengthens
/// the block. Requests to a website start at most [perSecond] a second on average, with a burst of
/// [burst] at once so a screen of thumbnails comes in together, and once it refuses, none
/// are sent until it said to come back, or for 15 seconds, then a minute, then five; listeners are
/// told on a refusal and again when the pause ends, so a picture that failed meanwhile is asked
/// again.
class SiteCooldown extends ChangeNotifier {
  SiteCooldown({DateTime Function()? now, this.notifies = true}) : _now = now ?? DateTime.now;

  static final shared = SiteCooldown();
  static const steps = [Duration(seconds: 15), Duration(seconds: 60), Duration(seconds: 300)];
  /// A screen of thumbnails is two or three dozen pictures: they start together, and scrolling on
  /// keeps a steady 16 a second. Eight a second without a burst made a fast scroll stall for
  /// seconds at a time, each new screen waiting behind the one before.
  static const perSecond = 16.0;
  static const burst = 32.0;
  static const longest = Duration(minutes: 30);

  final DateTime Function() _now;
  final bool notifies;
  final _until = <String, DateTime>{};
  final _strikes = <String, int>{};
  /// Each website's starts in hand (a token bucket), and when it was last filled.
  final _tokens = <String, ({double count, DateTime at})>{};

  /// The website a host belongs to: a refusal pauses all of its addresses.
  static String? site(String? host) => host == null || host.isEmpty ? null : SiteClearance.domain(host);

  /// Whether a website is refusing now, and until when.
  DateTime? cooling(String? host) {
    final site = SiteCooldown.site(host);
    if (site == null) return null;
    final date = _until[site];
    if (date == null) return null;
    if (date.isAfter(_now())) return date;
    _until.remove(site);
    return null;
  }

  /// Websites refusing now, for the notice.
  List<({String site, DateTime until})> get refusing {
    final now = _now();
    return [
      for (final MapEntry(:key, :value) in _until.entries)
        if (value.isAfter(now)) (site: key, until: value),
    ]..sort((a, b) => a.site.compareTo(b.site));
  }

  /// Waits for this request's turn to start.
  Future<void> pace(String? host) async {
    final site = SiteCooldown.site(host);
    if (site == null) return;
    final now = _now();
    final bucket = _tokens[site];
    final held = bucket == null ? burst : math.min(burst, bucket.count + now.difference(bucket.at).inMicroseconds / 1e6 * perSecond);
    _tokens[site] = (count: held - 1, at: now);
    if (held >= 1) return;
    await Future<void>.delayed(Duration(microseconds: ((1 - held) / perSecond * 1e6).round()));
  }

  void answered(String? host) {
    final site = SiteCooldown.site(host);
    if (site == null) return;
    // An answer after the pause ended starts the count again.
    final until = _until[site];
    if (until != null && until.isAfter(_now())) return;
    _until.remove(site);
    _strikes.remove(site);
  }

  /// Records a refusal; each one in a row pauses the website longer.
  DateTime? refused(String? host, {Duration? retryAfter}) {
    final site = SiteCooldown.site(host);
    if (site == null) return null;
    final strike = _strikes[site] ?? 0;
    _strikes[site] = strike + 1;
    var pause = steps[strike < steps.length ? strike : steps.length - 1];
    if (retryAfter != null && retryAfter > pause) pause = retryAfter;
    if (pause > longest) pause = longest;
    final date = _now().add(pause);
    final previous = _until[site];
    final until = _until[site] = previous != null && previous.isAfter(date) ? previous : date;
    if (notifies) {
      notifyListeners();
      Timer(until.difference(_now()) + const Duration(milliseconds: 500), notifyListeners);
    }
    return until;
  }

  /// Asked to try again now: the pause ends and the website takes its usual route again.
  void clear(String site) {
    _until.remove(site);
    _strikes.remove(site);
    _tokens.remove(site);
    FilteredNetworkFetcher.routed?.forgetSite(site);
    if (notifies) notifyListeners();
  }

  /// Every pause ends; used by Reset Website Routes.
  void clearAll() {
    final had = _until.isNotEmpty;
    _until.clear();
    _strikes.clear();
    _tokens.clear();
    if (notifies && had) notifyListeners();
  }

  /// A refusal, with how long the website asked to wait if it said; null for any other answer.
  /// A 403 is a refusal only when it is a bot shield's block page: one image may be private.
  static ({Duration? retryAfter})? refusal(int statusCode, Map<String, List<String>> headers) {
    String? header(String name) {
      for (final MapEntry(:key, :value) in headers.entries) {
        if (key.toLowerCase() == name) return value.firstOrNull;
      }
      return null;
    }

    final seconds = double.tryParse(header('retry-after')?.trim() ?? '');
    final retryAfter = seconds == null || seconds < 0 ? null : Duration(milliseconds: (seconds * 1000).round());
    switch (statusCode) {
      case 429 || 503:
        return (retryAfter: retryAfter);
      case 403:
        final shield =
            header('cf-mitigated') != null ||
            ((header('server')?.toLowerCase().contains('cloudflare') ?? false) && (header('content-type')?.toLowerCase().contains('text/html') ?? false));
        return shield ? (retryAfter: retryAfter) : null;
      default:
        return null;
    }
  }
}

/// Pictures asked for in bulk (thumbnails, the viewer, video pictures): paced per website and held
/// back while a website is refusing, so scrolling fast through a long list never looks like an
/// attack to it. The routed fetcher underneath has already asked the other route once.
class SiteGuardedFetcher implements HttpFetcher {
  SiteGuardedFetcher(this.inner, {this.cooldownOverride});
  final HttpFetcher inner;

  /// Tests keep their own; the app uses [SiteCooldown.shared].
  final SiteCooldown? cooldownOverride;
  SiteCooldown get cooldown => cooldownOverride ?? SiteCooldown.shared;

  @override
  Future<HttpReply> send(HttpExchange request) async {
    final host = request.url.host;
    final until = cooldown.cooling(host);
    if (until != null) throw SiteRefusing(host, until);
    await cooldown.pace(host);
    final reply = await inner.send(request);
    final refusal = SiteCooldown.refusal(reply.statusCode, reply.headers);
    if (refusal == null) {
      cooldown.answered(host);
    } else {
      cooldown.refused(host, retryAfter: refusal.retryAfter);
    }
    return reply;
  }
}
