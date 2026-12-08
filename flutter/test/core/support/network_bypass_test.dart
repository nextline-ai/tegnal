import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_errors.dart';
import 'package:tegnal/core/content/content_transport.dart';
import 'package:tegnal/core/support/network_bypass.dart';

/// A TLS 1.2-shaped ClientHello record whose last extension names [host].
List<int> hello(String host) {
  final name = host.codeUnits;
  List<int> short(int value) => [value >> 8, value & 0xFF];
  final serverName = [...short(0), ...short(name.length + 5), ...short(name.length + 3), 0, ...short(name.length), ...name];
  final extensions = [...short(21), ...short(4), 0, 0, 0, 0, ...serverName];
  final body = [3, 3, ...List.filled(32, 7), 0, ...short(2), 0x13, 0x01, 1, 0, ...short(extensions.length), ...extensions];
  final handshake = [1, 0, ...short(body.length), ...body];
  return [0x16, 3, 1, ...short(handshake.length), ...handshake];
}

/// A website on this device: it cuts the first [refusals] connections after reading the hello,
/// then answers each later one with what it received, behind a mark.
Future<ServerSocket> website({required int refusals, required int expected}) async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  var left = refusals;
  server.listen((socket) {
    final bytes = <int>[];
    var answered = false;
    socket.listen((chunk) {
      bytes.addAll(chunk);
      if (answered || bytes.length < expected) return;
      answered = true;
      if (left > 0) {
        left -= 1;
        socket.destroy();
      } else {
        socket.add([0xAA, ...bytes]);
        // Hangs up as a website does. A half-close, `close()` while still reading, is not always seen on Windows.
        socket.flush().then((_) => socket.destroy(), onError: (Object _) => socket.destroy());
      }
    }, onError: (Object _) {});
  });
  return server;
}

Future<({String head, List<int> body})> exchange(int proxy, int target, List<int> hello) async {
  final client = await Socket.connect(InternetAddress.loopbackIPv4, proxy);
  final incoming = StreamIterator<Uint8List>(client);
  try {
    client.add(latin1.encode('CONNECT 127.0.0.1:$target HTTP/1.1\r\nHost: 127.0.0.1:$target\r\n\r\n'));
    await client.flush();
    final bytes = <int>[];
    int end() => latin1.decode(bytes).indexOf('\r\n\r\n');
    while (end() < 0) {
      if (!await incoming.moveNext()) throw const SocketException('closed');
      bytes.addAll(incoming.current);
    }
    final head = latin1.decode(bytes.sublist(0, end()));
    final body = bytes.sublist(end() + 4);
    if (!head.contains(' 200 ')) return (head: head, body: const <int>[]);
    client.add(hello);
    await client.flush();
    while (await incoming.moveNext()) {
      body.addAll(incoming.current);
    }
    return (head: head, body: body);
  } finally {
    client.destroy();
  }
}

void main() {
  test('the server name is found and is never whole in one piece', () {
    const host = 'filtered.example';
    final record = hello(host);
    expect(ClientHelloSplitter.recordLength(record), record.length);
    final range = ClientHelloSplitter.serverNameRange(record)!;
    expect(String.fromCharCodes(record.sublist(range.$1, range.$2)), host);

    final segments = ClientHelloSplitter.pieces(record, HelloSplitMode.segments);
    expect(segments, hasLength(2));
    expect([for (final piece in segments) ...piece], record);
    for (final piece in segments) {
      expect(latin1.decode(piece).contains(host), isFalse);
    }

    final records = ClientHelloSplitter.pieces(record, HelloSplitMode.records);
    expect(records, hasLength(2));
    final joined = <int>[];
    for (final piece in records) {
      expect(ClientHelloSplitter.recordLength(piece), piece.length);
      expect(piece.sublist(0, 3), record.sublist(0, 3));
      expect(latin1.decode(piece).contains(host), isFalse);
      joined.addAll(piece.sublist(5));
    }
    expect(joined, record.sublist(5));
  });

  test('broken hellos are left alone', () {
    expect(ClientHelloSplitter.recordLength([0x17, 3, 3, 0, 1, 0]), isNull);
    expect(ClientHelloSplitter.serverNameRange([0x16, 3, 1, 0, 2, 1, 0]), isNull);
    final record = hello('a.example');
    for (var length = 0; length < record.length; length++) {
      ClientHelloSplitter.serverNameRange(record.sublist(0, length));
    }
    expect(ClientHelloSplitter.pieces([0x16, 3, 1], HelloSplitMode.records), [
      [0x16, 3, 1],
    ]);
  });

  test('the tunnel carries the hello and the answer', () async {
    final record = hello('filtered.example');
    final site = await website(refusals: 0, expected: record.length);
    final proxy = HelloSplitProxy(patience: const Duration(seconds: 3));
    await proxy.start();
    addTearDown(() async {
      await proxy.stop();
      await site.close();
    });
    final reply = await exchange(proxy.port!, site.port, record);
    expect(reply.head, startsWith('HTTP/1.1 200'));
    expect(reply.body, [0xAA, for (final piece in ClientHelloSplitter.pieces(record, HelloSplitMode.records)) ...piece]);
  });

  test('a cut connection is tried again another way, and that way is kept', () async {
    final record = hello('filtered.example');
    final site = await website(refusals: 1, expected: record.length);
    final proxy = HelloSplitProxy(patience: const Duration(seconds: 3));
    final attempts = <HelloSplitMode>[];
    proxy.onAttempt = (_, attempt) => attempts.add(attempt.mode);
    await proxy.start();
    addTearDown(() async {
      await proxy.stop();
      await site.close();
    });
    expect((await exchange(proxy.port!, site.port, record)).body, [0xAA, ...record]);
    expect(attempts, [HelloSplitMode.records, HelloSplitMode.segments]);

    attempts.clear();
    expect((await exchange(proxy.port!, site.port, record)).body, [0xAA, ...record]);
    expect(attempts, [HelloSplitMode.segments]);
  });

  test('only tunnels to web ports are accepted', () async {
    final proxy = HelloSplitProxy();
    await proxy.start();
    addTearDown(proxy.stop);
    expect((await exchange(proxy.port!, 25, const [])).head, startsWith('HTTP/1.1 403'));
  });

  test('the route on its own thread carries the hello and the answer, and stops', () async {
    final record = hello('filtered.example');
    final site = await website(refusals: 0, expected: record.length);
    final route = SplitRoute();
    await route.start();
    addTearDown(() async {
      await route.stop();
      await site.close();
    });
    expect(route.port, isNotNull);
    final reply = await exchange(route.port!, site.port, record);
    expect(reply.head, startsWith('HTTP/1.1 200'));
    expect(reply.body, [0xAA, for (final piece in ClientHelloSplitter.pieces(record, HelloSplitMode.records)) ...piece]);
    await route.stop();
    expect(route.port, isNull);
  });

  test('a request through the threaded route reports a failure as a network error, and none without a route', () async {
    final route = SplitRoute();
    final fetcher = ThreadedSplitFetcher(route: route);
    HttpExchange get(int port) => HttpExchange(method: 'GET', url: Uri.parse('https://127.0.0.1:$port/'), headers: const {}, timeout: const Duration(seconds: 5));
    expect(() => fetcher.send(get(443)), throwsA(isA<NetworkError>()), reason: 'No route yet: the next one is tried');
    await route.start();
    addTearDown(route.stop);
    // Nothing listens there: the tunnel closes, and the failure crosses back from the route's thread.
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = closed.port;
    await closed.close();
    await expectLater(fetcher.send(get(port)), throwsA(isA<NetworkError>()));
  });

  test('the split fetcher answers as a cut connection while there is no route', () {
    final fetcher = SplitHelloFetcher(port: () => null);
    expect(fetcher.client, isA<HttpClient>());
  });
}
