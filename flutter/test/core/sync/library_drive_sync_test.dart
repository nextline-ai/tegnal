import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/swift_json.dart';
import 'package:tegnal/core/sync/desktop_google_auth.dart';
import 'package:tegnal/core/sync/library_drive_sync.dart';

/// A Drive folder shared by fake devices; nothing contacts Google.
class FakeDrive {
  final files = <String, (String name, Uint8List data, int revision)>{};
  int _revision = 0;
  int _created = 0;
  int downloads = 0;
}

class FakeBackend implements DriveBackend {
  FakeBackend(this.drive, {this.configured = true, this.accountID = 'account-1'});
  final FakeDrive drive;
  final bool configured;
  String accountID;
  bool signedIn = false;
  bool revoked = false;
  bool authorized = true;
  int restores = 0;
  DriveAccount? lastKnown;

  @override
  bool get isConfigured => configured;

  @override
  Future<DriveAccount?> restore({DriveAccount? known}) async => (lastKnown = known) == known && ++restores > 0 && signedIn ? DriveAccount(id: accountID, email: 'person@example.com') : null;

  @override
  Future<DriveAccount> connect() async {
    signedIn = true;
    return DriveAccount(id: accountID, email: 'person@example.com');
  }

  @override
  Future<void> disconnect() async {
    signedIn = false;
    revoked = true;
  }

  void _check() {
    if (!authorized) throw const DriveAuthorizationError();
  }

  @override
  Future<String> folder() async {
    _check();
    return 'folder';
  }

  @override
  Future<List<DriveFile>> documents(String folder) async {
    _check();
    return [
      for (final MapEntry(:key, value: (name, data, revision)) in drive.files.entries) DriveFile(id: key, name: name, size: data.length, modified: '$revision'),
    ];
  }

  @override
  Future<Uint8List> download(String fileID) async {
    _check();
    drive.downloads += 1;
    return drive.files[fileID]!.$2;
  }

  @override
  Future<String> upload(String folder, String name, Uint8List data, {String? fileID}) async {
    _check();
    // Drive answers an update of a file deleted meanwhile with 404.
    if (fileID != null && !drive.files.containsKey(fileID)) throw const DriveRequestError(404);
    final id = fileID ?? 'file-${++drive._created}';
    drive.files[id] = (name, data, ++drive._revision);
    return id;
  }
}

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('drive-sync-'));
  tearDown(() => root.deleteSync(recursive: true));

  ({LibraryDriveSync sync, AppDatabase database, FakeBackend backend, AppPreferences preferences}) device(
    FakeDrive drive,
    String name, {
    bool configured = true,
  }) {
    final preferences = AppPreferences.memory();
    final database = AppDatabase.inMemory(preferences: preferences);
    final backend = FakeBackend(drive, configured: configured);
    final sync = LibraryDriveSync(
      backend: backend,
      database: database,
      booru: BooruStore.inMemory(preferences: preferences),
      defaults: preferences.defaults,
      booruDefaults: preferences.booruDefaults,
      directory: Directory('${root.path}/$name'),
    );
    return (sync: sync, database: database, backend: backend, preferences: preferences);
  }

  test('sync is off by default and explains a build without a client ID', () {
    final drive = FakeDrive();
    final off = device(drive, 'off');
    expect(off.sync.enabled, isFalse);
    expect(off.sync.status, L10n.text('Sync Off'));
    final unconfigured = device(drive, 'unconfigured', configured: false);
    expect(unconfigured.sync.status, L10n.text('Google Drive backup is coming soon. For now, back up manually to a local file in Library Management.'));
  });

  test('two devices merge their libraries through their own documents', () async {
    final drive = FakeDrive();
    final a = device(drive, 'a'), b = device(drive, 'b');
    a.database.upsertWork(galleryId: 100, title: 'First');
    b.database.upsertWork(galleryId: 200, title: 'Second');
    expect(await a.sync.connect(), isNull);
    await a.sync.synchronize();
    expect(await b.sync.connect(), isNull);
    await b.sync.synchronize();
    await a.sync.synchronize();
    expect(a.database.getWork(200)?.title, 'Second');
    expect(b.database.getWork(100)?.title, 'First');
    expect(drive.files.values.map((file) => file.$1).toSet(), hasLength(2), reason: 'Each device writes only its own document');
    expect(a.sync.status, L10n.text('Google Drive Sync On'));
    expect(a.sync.cloudDocumentCount, 2);
    expect(a.sync.lastSynced, isNotNull);

    // A deletion on one device removes the work everywhere, even after a restart.
    a.database.deleteWork(200);
    await a.sync.synchronize();
    await b.sync.synchronize();
    expect(b.database.getWork(200), isNull);
    final restarted = LibraryDriveSync(
      backend: a.backend,
      database: a.database,
      booru: BooruStore.inMemory(preferences: a.preferences),
      defaults: a.preferences.defaults,
      booruDefaults: a.preferences.booruDefaults,
      directory: Directory('${root.path}/a'),
    );
    expect(restarted.enabled, isTrue);
    await restarted.synchronize();
    expect(a.database.getWork(200), isNull);
  });

  test('after a restore the next sync sends the restored library over edits made elsewhere', () async {
    for (final restored in [false, true]) {
      final drive = FakeDrive();
      final a = device(drive, 'a-$restored'), b = device(drive, 'b-$restored');
      a.database.upsertWork(galleryId: 2, title: 'Two');
      await a.sync.connect();
      await b.sync.connect();
      await b.sync.synchronize();
      await a.sync.synchronize();
      await b.sync.synchronize();
      expect(b.database.getWork(2)?.title, 'Two');
      // The other device edits the work, and a restore on this one puts it back as it was.
      b.database.upsertWork(galleryId: 2, title: 'Edited elsewhere', overwriteMetadata: true);
      await b.sync.synchronize();
      if (restored) {
        a.preferences.defaults.set(LibraryDriveSync.replacedKey, unixSeconds());
        a.sync.libraryRestored();
      }
      await a.sync.synchronize();
      expect(a.database.getWork(2)?.title, restored ? 'Two' : 'Edited elsewhere', reason: 'restored: $restored');
      expect(a.preferences.defaults.object(LibraryDriveSync.replacedKey), isNull, reason: 'The signal is used once');
      await b.sync.synchronize();
      expect(b.database.getWork(2)?.title, restored ? 'Two' : 'Edited elsewhere');
    }
  });

  test('a restore signal waits through passes that cannot run and is used by the first that records it', () async {
    // docs/features/library-data-safety.md, rule 3: the marker stays until a pass has recorded it, across launches.
    final drive = FakeDrive();
    final a = device(drive, 'a'), b = device(drive, 'b');
    a.database.upsertWork(galleryId: 2, title: 'Two');
    a.database.upsertWork(galleryId: 3, title: 'Three');
    await a.sync.connect();
    await b.sync.connect();
    await a.sync.synchronize();
    await b.sync.synchronize();
    expect(b.database.getWork(3), isNotNull);
    // The restore of a backup without work 3, while Drive cannot be reached.
    a.database.deleteWork(3);
    a.preferences.defaults.set(LibraryDriveSync.replacedKey, unixSeconds());
    a.sync.libraryRestored();
    a.backend.authorized = false;
    await a.sync.synchronize();
    expect(a.preferences.defaults.object(LibraryDriveSync.replacedKey), isNotNull, reason: 'Nothing was recorded yet');
    a.backend.authorized = true;
    await a.sync.restore();
    await a.sync.synchronize();
    expect(a.preferences.defaults.object(LibraryDriveSync.replacedKey), isNull);
    await b.sync.synchronize();
    expect(b.database.getWork(3), isNull, reason: 'The other device follows the restored library');
  });

  test("this device's document deleted from Drive is written anew instead of failing every pass", () async {
    final drive = FakeDrive();
    final a = device(drive, 'a'), b = device(drive, 'b');
    a.database.upsertWork(galleryId: 1, title: 'One');
    await a.sync.connect();
    expect(drive.files, hasLength(1));
    // Deleted on another device (Delete All Google Drive Data) or by hand; this device still knows its old ID.
    drive.files.clear();
    a.database.upsertWork(galleryId: 2, title: 'Two');
    await a.sync.synchronize();
    expect(a.sync.status, L10n.text('Google Drive Sync On'));
    expect(drive.files.values.single.$1, 'library-${a.sync.device}.json');
    await b.sync.connect();
    expect(b.database.getWork(1), isNotNull);
    expect(b.database.getWork(2), isNotNull);
  });

  test('a remembered account that is not the signed-in one never syncs', () async {
    final drive = FakeDrive();
    final a = device(drive, 'a');
    a.database.upsertWork(galleryId: 1);
    await a.sync.connect();
    final files = Map.of(drive.files);
    // The device is now signed in to another Google account than the one remembered here.
    a.backend.accountID = 'account-2';
    final relaunched = LibraryDriveSync(
      backend: a.backend,
      database: a.database,
      booru: BooruStore.inMemory(preferences: a.preferences),
      defaults: a.preferences.defaults,
      booruDefaults: a.preferences.booruDefaults,
      directory: Directory('${root.path}/a'),
    );
    await relaunched.restore();
    expect(relaunched.account, isNull);
    a.database.upsertWork(galleryId: 2);
    await relaunched.synchronize();
    expect(relaunched.status, L10n.text('Sign in to Google to sync.'));
    expect(drive.files.keys, files.keys);
    expect(drive.files.values.map((file) => file.$3), files.values.map((file) => file.$3), reason: 'Nothing was written');
    expect(jsonDecode(a.preferences.defaults.string(LibraryDriveSync.accountKey)!)['id'], 'account-1', reason: 'The remembered account stays');
  });

  test('the oldest TEGNAL folder is the one, so two first connections settle on the same folder', () async {
    final queries = <Map<String, String>>[];
    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path.endsWith('/drive/v3/files')) {
        queries.add(request.url.queryParameters);
        return http.Response(jsonEncode({'files': [{'id': 'oldest'}, {'id': 'newer'}]}), 200);
      }
      return http.Response('', 404);
    });
    final backend = GoogleDriveBackend(client: client, desktop: _SignedInDesktop());
    expect(await backend.restore(), isNotNull);
    expect(await backend.folder(), 'oldest');
    expect(queries.single['orderBy'], 'createdTime');
  });

  test('an unchanged peer document is not downloaded again', () async {
    final drive = FakeDrive();
    final a = device(drive, 'a'), b = device(drive, 'b');
    await a.sync.connect();
    await a.sync.synchronize();
    await b.sync.connect();
    await b.sync.synchronize();
    final count = drive.downloads;
    await b.sync.synchronize();
    expect(drive.downloads, count);
  });

  test('an unreadable peer file does not block healthy documents', () async {
    final drive = FakeDrive();
    final a = device(drive, 'a'), b = device(drive, 'b');
    a.database.upsertWork(galleryId: 42);
    await a.sync.connect();
    await a.sync.synchronize();
    drive.files['broken'] = ('library-broken.json', Uint8List.fromList(utf8.encode('interrupted')), 99);
    await b.sync.connect();
    await b.sync.synchronize();
    expect(b.database.getWork(42), isNotNull);
    expect(b.sync.status, L10n.text('Some Google Drive files could not be read. Other changes were merged. Try syncing again.'));
  });

  test('lost Drive access asks to sign in again and keeps local data', () async {
    final drive = FakeDrive();
    final a = device(drive, 'a');
    a.database.upsertWork(galleryId: 7);
    await a.sync.connect();
    a.backend.authorized = false;
    await a.sync.synchronize();
    expect(a.sync.status, L10n.text('Sign in to Google to sync.'));
    expect(a.database.getWork(7), isNotNull);
  });

  test('disconnecting turns sync off, revokes and stops later passes', () async {
    final drive = FakeDrive();
    final a = device(drive, 'a');
    await a.sync.connect();
    await a.sync.synchronize();
    await a.sync.disconnect();
    expect(a.backend.revoked, isTrue);
    expect(a.sync.enabled, isFalse);
    expect(a.sync.account, isNull);
    final files = drive.files.length;
    a.database.upsertWork(galleryId: 1);
    await a.sync.synchronize();
    expect(drive.files.length, files);
    expect(a.sync.status, L10n.text('Sync Off'));
  });

  test('launch never asks Google Sign-In before a person connects, and restores after they do', () async {
    final drive = FakeDrive();
    final a = device(drive, 'a');
    // A device-wide Google account is there, but this app was never connected.
    a.backend.signedIn = true;
    await a.sync.restore();
    expect(a.backend.restores, 0);
    expect(a.sync.account, isNull);

    await a.sync.connect();
    final relaunched = LibraryDriveSync(
      backend: a.backend,
      database: a.database,
      booru: BooruStore.inMemory(preferences: a.preferences),
      defaults: a.preferences.defaults,
      booruDefaults: a.preferences.booruDefaults,
      directory: Directory('${root.path}/a'),
    );
    // Sync turned off still keeps the account for Drive backups.
    relaunched.enabled = false;
    await relaunched.restore();
    expect(a.backend.restores, 1);
    expect(relaunched.account, isNotNull);
    // The launch names the remembered account, so the backend needs no sign-in to find it.
    expect(a.backend.lastKnown?.id, 'account-1');
    expect(a.backend.lastKnown?.email, 'person@example.com');

    await relaunched.disconnect();
    expect(a.preferences.defaults.string(LibraryDriveSync.accountKey), isNull);
    await relaunched.restore();
    expect(a.backend.restores, 1);
  });

  test('Google Drive is suggested once, only to someone who never connected it', () async {
    final drive = FakeDrive();
    final a = device(drive, 'a');
    expect(a.sync.shouldSuggest, isTrue);
    a.sync.markSuggested();
    expect(a.sync.shouldSuggest, isFalse);

    final b = device(drive, 'b');
    await b.sync.connect();
    expect(b.sync.hasConnected, isTrue);
    expect(b.sync.shouldSuggest, isFalse, reason: 'Someone already connected is never asked');

    final unconfigured = device(drive, 'c', configured: false);
    expect(unconfigured.sync.shouldSuggest, isFalse);
  });
}

/// A desktop sign-in that is already there, so the Drive client can be tried without Google.
class _SignedInDesktop extends DesktopGoogleAuth {
  _SignedInDesktop() : super(clientID: 'id', clientSecret: 'secret', scopes: GoogleDriveBackend.scopes);

  @override
  Future<DesktopGoogleAccount?> restore() async => const DesktopGoogleAccount(id: 'account-1', email: 'person@example.com');

  @override
  Future<String> accessToken() async => 'token';
}
