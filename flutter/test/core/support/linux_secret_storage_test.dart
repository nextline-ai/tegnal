import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/secure_secret_store.dart';

void main() {
  test('Flatpak always has the secret portal', () async {
    expect(await LinuxSecretService.reachable(environment: const {'FLATPAK_ID': 'work.nextline.tegnal'}), isTrue);
  });

  test('no session bus means no Secret Service', () async {
    expect(await LinuxSecretService.reachable(environment: const {}), isFalse);
  });

  test('an unreachable bus counts as no Secret Service, never an error', () async {
    expect(await LinuxSecretService.reachable(environment: const {'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/nonexistent/bus'}), isFalse);
  });

  test('the file fallback keeps secrets for the owner only and survives a restart', () async {
    final directory = await Directory.systemTemp.createTemp('tegnal-secrets-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/nested/secrets.json');
    final storage = OwnerOnlyFileStorage(file);

    expect(await storage.readAll(), isEmpty);
    await Future.wait([storage.write('a', '1'), storage.write('b', '2'), storage.delete('a')]);
    expect(await storage.readAll(), {'b': '2'});
    expect(await OwnerOnlyFileStorage(file).readAll(), {'b': '2'});
    final mode = (await file.stat()).mode & 0x1ff;
    expect(mode.toRadixString(8), '600');
  });

  test('a damaged file reads as empty instead of failing the launch', () async {
    final directory = await Directory.systemTemp.createTemp('tegnal-secrets-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/secrets.json')..writeAsStringSync('{not json');
    expect(await OwnerOnlyFileStorage(file).readAll(), isEmpty);
  });
}
