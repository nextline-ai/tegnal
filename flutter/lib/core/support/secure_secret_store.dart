import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../content/site_account.dart';
import 'app_platform.dart';

/// The asynchronous key-value secure storage behind [SecureSecretStore].
abstract interface class SecureStorage {
  Future<Map<String, String>> readAll();
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Android Keystore-wrapped storage (`flutter_secure_storage`), the app's keychain; on a computer the
/// system's own (on Windows a file encrypted with DPAPI for the Windows user, on Linux the Secret Service). A Linux desktop without a
/// Secret Service (no keyring daemon) gets [OwnerOnlyFileStorage] instead: asking libsecret there
/// aborts the whole app from native code.
class KeystoreStorage implements SecureStorage {
  KeystoreStorage([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage(aOptions: AndroidOptions());
  final FlutterSecureStorage _storage;

  static Future<SecureStorage?>? _linuxFallback;

  /// Null when the system store is used; checked once per launch.
  static Future<SecureStorage?> _fallback() {
    if (kIsWeb || !Platform.isLinux) return Future.value();
    return _linuxFallback ??= () async {
      if (await LinuxSecretService.reachable()) return null;
      final directory = await getApplicationSupportDirectory();
      return OwnerOnlyFileStorage(File('${directory.path}/secrets.json'));
    }();
  }

  @override
  Future<Map<String, String>> readAll() async => await (await _fallback())?.readAll() ?? await _storage.readAll();
  @override
  Future<void> write(String key, String value) async {
    final fallback = await _fallback();
    return fallback == null ? _storage.write(key: key, value: value) : fallback.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    final fallback = await _fallback();
    return fallback == null ? _storage.delete(key: key) : fallback.delete(key);
  }
}

/// Whether a Linux session has a Secret Service (GNOME Keyring, KWallet's, KeePassXC's) to keep secrets in.
abstract final class LinuxSecretService {
  static const name = 'org.freedesktop.secrets';

  /// The desktop portal, whose Secret interface gives a sandboxed libsecret the key to its own store.
  static const portal = 'org.freedesktop.portal.Desktop';

  /// The service must be running or startable on the session bus. Inside Flatpak libsecret also
  /// works without it when the desktop has a Secret portal (it then keeps an encrypted file in the
  /// app's data); not every desktop has one.
  static Future<bool> reachable({Map<String, String>? environment, DBusClient Function()? bus}) async {
    final env = environment ?? Platform.environment;
    final sandboxed = env.containsKey('FLATPAK_ID');
    if ((env['DBUS_SESSION_BUS_ADDRESS'] ?? '').isEmpty && bus == null) return false;
    DBusClient? client;
    try {
      // The bus named by the environment checked above, not necessarily this process's own.
      client = bus?.call() ?? DBusClient(DBusAddress(env['DBUS_SESSION_BUS_ADDRESS']!));
      final session = client;
      return await (() async {
        if (await session.nameHasOwner(name) || (await session.listActivatableNames()).contains(name)) return true;
        if (!sandboxed) return false;
        // Throws when the desktop's portal has no Secret interface.
        await DBusRemoteObject(session, name: portal, path: DBusObjectPath('/org/freedesktop/portal/desktop'))
            .getProperty('org.freedesktop.portal.Secret', 'version');
        return true;
      })().timeout(const Duration(seconds: 3));
    } on Object {
      return false;
    } finally {
      unawaited(client?.close().catchError((Object _) {}));
    }
  }
}

/// Secrets in one JSON file only the person's own account can read (mode 0600), for a Linux desktop
/// with no keyring. Writes replace the file whole, through a temporary file.
class OwnerOnlyFileStorage implements SecureStorage {
  OwnerOnlyFileStorage(this.file);
  final File file;
  Future<void> _queue = Future.value();

  @override
  Future<Map<String, String>> readAll() async {
    await _queue;
    return _read();
  }

  Future<Map<String, String>> _read() async {
    try {
      final decoded = jsonDecode(await file.readAsString());
      return decoded is Map ? {for (final MapEntry(:key, :value) in decoded.entries) if (key is String && value is String) key: value} : {};
    } on Object {
      return {};
    }
  }

  Future<void> _change(void Function(Map<String, String> values) change) {
    final next = _queue.then((_) async {
      final values = await _read();
      change(values);
      await file.parent.create(recursive: true);
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsString('');
      await Process.run('chmod', ['600', temporary.path]);
      await temporary.writeAsString(jsonEncode(values), flush: true);
      await temporary.rename(file.path);
    });
    _queue = next.catchError((Object _) {});
    return next;
  }

  @override
  Future<void> write(String key, String value) => _change((values) => values[key] = value);
  @override
  Future<void> delete(String key) => _change((values) => values.remove(key));
}

class MemorySecureStorage implements SecureStorage {
  final values = <String, String>{};
  @override
  Future<Map<String, String>> readAll() async => Map.of(values);
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// The synchronous [SecretStore] that [SiteAccount] reads, backed by secure storage.
/// Everything is read once at launch ([load]); reads are then served from memory, and
/// writes update memory at once and reach storage in order in the background.
class SecureSecretStore implements SecretStore {
  SecureSecretStore._(this._storage, this._values);

  /// Values are namespaced so other secure entries never mix with these.
  static const _prefix = 'tegnal.secret.';

  static Future<SecureSecretStore> load([SecureStorage? storage]) async {
    final backing = storage ?? KeystoreStorage();
    Map<String, String> all;
    try {
      final reading = backing.readAll();
      // Linux keeps secrets in the desktop's keyring (libsecret), which may be missing, locked or waiting on a password
      // prompt: the launch never waits on it for long.
      all = await (AppPlatform.isDesktop ? reading.timeout(const Duration(seconds: 5)) : reading);
    } on Object {
      // An unreadable store (a reset Keystore, no keyring on a computer) behaves as signed out.
      all = {};
    }
    return SecureSecretStore._(backing, {
      for (final MapEntry(:key, :value) in all.entries)
        if (key.startsWith(_prefix)) key.substring(_prefix.length): value,
    });
  }

  final SecureStorage _storage;
  final Map<String, String> _values;
  Future<void> _pending = Future.value();

  @override
  String? read(String name) => _values[name];

  @override
  void write(String name, String? value) {
    if (value == null) {
      _values.remove(name);
    } else {
      _values[name] = value;
    }
    _pending = _pending.then((_) async {
      try {
        if (value == null) {
          await _storage.delete(_prefix + name);
        } else {
          await _storage.write(_prefix + name, value);
        }
      } on Object {
        // Memory keeps the value for this run; the next launch reads what storage holds.
      }
    });
  }

  /// Completes once every earlier write reached storage.
  Future<void> flush() => _pending;
}
