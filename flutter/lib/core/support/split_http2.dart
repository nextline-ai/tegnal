import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:http2/http2.dart';

import '../content/content_errors.dart';
import '../content/content_transport.dart';
import 'perf_trace.dart';

/// HTTP/2 through the split route's proxy.
///
/// `dart:io` speaks HTTP/1.1 only: six connections to a website, one request on each at a time. A screen of
/// a filtered website's list asks for dozens of small files at once, and they waited in line behind one
/// another: half a second each where the plain route (Cronet, HTTP/2) took a sixth of one. Here one
/// connection per website carries them side by side. A website that does not offer HTTP/2, and a request
/// that fails before its answer began, go to [fallback]: HTTP/1.1 through the same proxy, as before.
class SplitHttp2Fetcher implements HttpFetcher {
  SplitHttp2Fetcher({required this.port, required this.fallback, this.onBadCertificate});

  /// The proxy's port, or null while it does not run.
  final int? Function() port;
  final HttpFetcher fallback;

  /// For tests: a local server's own certificate.
  final bool Function(X509Certificate certificate)? onBadCertificate;

  /// Requests on one connection at a time; the rest wait their turn. Websites allow a hundred or so.
  static const concurrent = 24;

  final _lines = <String, Future<_Line?>>{};
  final _plainOnly = <String>{};

  @override
  Future<HttpReply> send(HttpExchange request) async {
    final url = request.url;
    final key = '${url.host}:${url.port}';
    if (url.scheme != 'https' || _plainOnly.contains(key)) return fallback.send(request);
    for (var attempt = 0; attempt < 2; attempt++) {
      final opening = _lines[key] ??= _open(url.host, url.port, request.timeout);
      final _Line? line;
      try {
        line = await opening;
      } on Object catch (error) {
        if (identical(_lines[key], opening)) unawaited(_lines.remove(key));
        if (error is NetworkError) rethrow;
        if (error is TimeoutException) throw const NetworkError(NetworkErrorCode.timedOut);
        throw error is IOException ? IoHttpFetcher.networkError(error) : const NetworkError(NetworkErrorCode.networkConnectionLost);
      }
      if (line == null) {
        PerfTrace.event('split h1 only', detail: key);
        // The website speaks HTTP/1.1 only.
        _plainOnly.add(key);
        unawaited(_lines.remove(key));
        break;
      }
      if (!line.connection.isOpen && line.running == 0) {
        // Closed while idle, as websites do after a while: a new one takes its place.
        if (identical(_lines[key], opening)) unawaited(_lines.remove(key));
        unawaited(line.connection.terminate().catchError((Object _) {}));
        continue;
      }
      try {
        return await line.ask(request);
      } on _NoAnswer {
        // Nothing of an answer came: the connection went away under the request. It is asked once more on a
        // new connection, then the old way.
        if (identical(_lines[key], opening)) unawaited(_lines.remove(key));
        // Only a request that is safe to send twice is sent again.
        if (request.method != 'GET' && request.method != 'HEAD') throw const NetworkError(NetworkErrorCode.networkConnectionLost);
      }
    }
    return fallback.send(request);
  }

  Future<_Line?> _open(String host, int websitePort, Duration timeout) async {
    final proxy = port();
    if (proxy == null) throw const NetworkError(NetworkErrorCode.secureConnectionFailed);
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, proxy, timeout: timeout);
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
      socket.add(latin1.encode('CONNECT $host:$websitePort HTTP/1.1\r\nHost: $host:$websitePort\r\n\r\n'));
      await socket.flush();
      // The proxy's answer ends at the first empty line; nothing follows it before the hello is sent.
      final head = Completer<String>();
      final bytes = <int>[];
      socket.listen(
        (chunk) {
          if (head.isCompleted) return;
          bytes.addAll(chunk);
          if (latin1.decode(bytes).contains('\r\n\r\n')) head.complete(latin1.decode(bytes));
        },
        onError: (Object error) => head.isCompleted ? null : head.completeError(error),
        onDone: () => head.isCompleted ? null : head.completeError(const SocketException('Connection reset by the proxy')),
      );
      final answer = await head.future.timeout(timeout);
      if (!answer.startsWith('HTTP/1.1 200')) throw const NetworkError(NetworkErrorCode.cannotConnectToHost);
      final secure = await SecureSocket.secure(
        socket,
        host: host,
        supportedProtocols: const ['h2', 'http/1.1'],
        onBadCertificate: onBadCertificate,
      ).timeout(timeout);
      if (secure.selectedProtocol != 'h2') {
        secure.destroy();
        return null;
      }
      PerfTrace.event('split h2', detail: host);
      return _Line(ClientTransportConnection.viaSocket(secure));
    } on Object {
      socket.destroy();
      rethrow;
    }
  }
}

/// The request never reached an answer on this connection.
class _NoAnswer implements Exception {
  const _NoAnswer();
}

/// One HTTP/2 connection to a website and the requests on it.
class _Line {
  _Line(this.connection);

  final ClientTransportConnection connection;
  int running = 0;
  final _waiting = Queue<Completer<void>>();

  static const _hopByHop = {'host', 'connection', 'keep-alive', 'proxy-connection', 'transfer-encoding', 'upgrade', 'content-length'};

  Future<void> _turn() async {
    if (running < SplitHttp2Fetcher.concurrent) {
      running += 1;
      return;
    }
    final turn = Completer<void>();
    _waiting.add(turn);
    await turn.future;
  }

  void _done() {
    if (_waiting.isNotEmpty) {
      _waiting.removeFirst().complete();
    } else {
      running -= 1;
    }
  }

  Future<HttpReply> ask(HttpExchange request) async {
    await _turn();
    var released = false;
    void release() {
      if (released) return;
      released = true;
      _done();
    }

    final url = request.url;
    final sent = request.body;
    final hasBody = sent != null && sent.isNotEmpty;
    var encodes = false;
    final headers = [
      Header.ascii(':method', request.method),
      Header.ascii(':scheme', 'https'),
      Header.ascii(':authority', url.hasPort ? '${url.host}:${url.port}' : url.host),
      Header.ascii(':path', '${url.path.isEmpty ? '/' : url.path}${url.hasQuery ? '?${url.query}' : ''}'),
      for (final MapEntry(:key, :value) in request.headers.entries)
        if (!_hopByHop.contains(key.toLowerCase())) Header(ascii.encode(key.toLowerCase()), utf8.encode(value)),
      if (hasBody) Header.ascii('content-length', '${sent.length}'),
    ];
    for (final name in request.headers.keys) {
      if (name.toLowerCase() == 'accept-encoding') encodes = true;
    }
    // As `dart:io` does on its own: the answer may come packed, and is unpacked here.
    if (!encodes) headers.add(Header.ascii('accept-encoding', 'gzip'));

    final ClientTransportStream stream;
    try {
      stream = connection.makeRequest(headers, endStream: !hasBody);
      if (hasBody) stream.sendData(sent, endStream: true);
    } on Object catch (error) {
      PerfTrace.event('split h2 no stream', detail: '${url.host} $error');
      release();
      throw const _NoAnswer();
    }

    final head = Completer<HttpReply>();
    late final StreamSubscription<StreamMessage> reading;
    late final StreamController<List<int>> body;
    void end() {
      release();
      if (!body.isClosed) unawaited(body.close());
    }

    void abort() {
      if (released) return;
      stream.terminate();
      unawaited(reading.cancel());
      end();
    }

    body = StreamController<List<int>>(onPause: () => reading.pause(), onResume: () => reading.resume(), onCancel: abort);
    reading = stream.incomingMessages.listen(
      (message) {
        if (message is DataStreamMessage) {
          if (head.isCompleted && !body.isClosed) body.add(message.bytes);
          return;
        }
        if (message is! HeadersStreamMessage || head.isCompleted) return;
        final fields = <String, List<String>>{};
        var status = 0;
        for (final header in message.headers) {
          final name = ascii.decode(header.name, allowInvalid: true), value = utf8.decode(header.value, allowMalformed: true);
          if (name == ':status') {
            status = int.tryParse(value) ?? 0;
          } else if (!name.startsWith(':')) {
            (fields[name] ??= []).add(value);
          }
        }
        // An interim answer (100 Continue, 103 Early Hints) comes before the real one.
        if (status >= 100 && status < 200) return;
        var content = body.stream;
        if (fields['content-encoding']?.any((value) => value.toLowerCase().contains('gzip')) ?? false) {
          fields.remove('content-length');
          content = content.transform(gzip.decoder);
        }
        head.complete(HttpReply(statusCode: status, headers: fields, body: content, abort: abort));
      },
      onError: (Object error) {
        PerfTrace.event('split h2 stream error', detail: '${url.host}${url.path} head ${head.isCompleted} $error');
        if (!head.isCompleted) {
          head.completeError(const _NoAnswer());
        } else if (!body.isClosed) {
          body.addError(const NetworkError(NetworkErrorCode.networkConnectionLost));
        }
        end();
      },
      onDone: () {
        if (!head.isCompleted) head.completeError(const _NoAnswer());
        end();
      },
      cancelOnError: true,
    );
    try {
      return await head.future.timeout(request.timeout);
    } on TimeoutException {
      abort();
      throw const NetworkError(NetworkErrorCode.timedOut);
    }
  }
}
