import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_transport.dart';

void main() {
  test('aborting an answer whose body is being read ends it without a second listen', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.contentLength = -1;
      // Large enough to reach the client before the answer is finished.
      request.response.add(List.filled(256 * 1024, 1));
      await request.response.flush();
      // Never finishes on its own: only an abort ends it.
      await Future<void>.delayed(const Duration(seconds: 30));
    });
    addTearDown(() => server.close(force: true));

    final reply = await IoHttpFetcher().send(
      HttpExchange(method: 'GET', url: Uri.parse('http://127.0.0.1:${server.port}/'), headers: const {}, timeout: const Duration(seconds: 5)),
    );
    final errors = <Object>[];
    final done = Completer<void>();
    await runZonedGuarded(() async {
      reply.body.listen(
        (_) => reply.abort?.call(),
        onError: (_) {
          if (!done.isCompleted) done.complete();
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );
    }, (error, _) => errors.add(error));
    await done.future.timeout(const Duration(seconds: 5));
    expect(errors.whereType<StateError>(), isEmpty, reason: 'No "Stream has already been listened to"');
  });
}
