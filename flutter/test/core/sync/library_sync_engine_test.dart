import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/swift_json.dart';
import 'package:tegnal/core/sync/library_drive_sync.dart';
import 'package:tegnal/core/sync/library_sync_adapter.dart';
import 'package:tegnal/core/sync/library_sync_record.dart';

import 'library_drive_sync_test.dart' show FakeBackend, FakeDrive;

/// Ported from `LibrarySyncEngineTests`: one sync record per device (docs/features/library-data-safety.md),
/// on Google Drive, the one carrier here. Each device has its own databases; the Drive folder is in memory.
class _Device {
  _Device(this.name, this.sync, this.database, this.backend, this.preferences, this.directory);
  final String name;
  final LibraryDriveSync sync;
  final AppDatabase database;
  final FakeBackend backend;
  final AppPreferences preferences;
  final Directory directory;

  Future<void> run() => sync.synchronize();
  List<int> works() => database.listWorks().map((work) => work.galleryId).toList()..sort();
  void retitle(int id, String title) => database.upsertWork(galleryId: id, title: title, overwriteMetadata: true);

  /// The app starting again: a new sync object over the same databases, folder and account.
  LibraryDriveSync relaunched() => LibraryDriveSync(
    backend: backend,
    database: database,
    booru: sync.booru,
    defaults: preferences.defaults,
    booruDefaults: preferences.booruDefaults,
    directory: directory,
  );

  LibrarySyncLedger ledger() => LibrarySyncLedger.fromJson(decodeJsonValue(File('${directory.path}/${LibrarySyncEngine.ledgerName}').readAsBytesSync()));
}

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('library-sync-engine-'));
  tearDown(() => root.deleteSync(recursive: true));

  Future<_Device> device(FakeDrive drive, String name, {bool connect = true}) async {
    final preferences = AppPreferences.memory();
    final database = AppDatabase.inMemory(preferences: preferences);
    final backend = FakeBackend(drive);
    final directory = Directory('${root.path}/$name');
    final sync = LibraryDriveSync(
      backend: backend,
      database: database,
      booru: BooruStore.inMemory(preferences: preferences),
      defaults: preferences.defaults,
      booruDefaults: preferences.booruDefaults,
      directory: directory,
    );
    final result = _Device(name, sync, database, backend, preferences, directory);
    if (connect) {
      // Connecting runs the first pass; the libraries below are added after it unless a test says otherwise.
      backend.signedIn = true;
      sync.defaults.set(LibraryDriveSync.connectedKey, true);
      sync.defaults.set(LibraryDriveSync.accountKey, jsonEncode({'id': backend.accountID, 'email': 'person@example.com'}));
      sync.enabled = true;
    }
    return result;
  }

  LibrarySyncDocument document(FakeDrive drive, _Device device) =>
      LibrarySyncDocument.decode(drive.files.values.firstWhere((file) => file.$1 == 'library-${device.sync.device}.json').$2);

  // MARK: Rule 2: joining never overrides

  test('a device with a library but no record joins without undoing others', () async {
    final drive = FakeDrive();
    final phone = await device(drive, 'phone'), windows = await device(drive, 'windows');
    for (final id in [1, 2, 3]) {
      phone.database.upsertWork(galleryId: id, title: 'Original $id');
    }
    await phone.run();
    await windows.run();
    windows.database.deleteWork(2);
    windows.retitle(3, 'Renamed on Windows');
    await windows.run();

    // A new tablet restored from an old device backup: the old library, no sync record.
    final pad = await device(drive, 'pad');
    for (final id in [1, 2, 3]) {
      pad.database.upsertWork(galleryId: id, title: 'Original $id');
    }
    pad.database.upsertWork(galleryId: 4, title: 'Only on the pad');
    await pad.run();
    await windows.run();
    await phone.run();
    for (final device in [phone, pad, windows]) {
      expect(device.works(), [1, 3, 4], reason: '${device.name}: the deletion stays, the new work spreads');
      expect(device.database.getWork(3)?.title, 'Renamed on Windows', reason: device.name);
    }
  });

  // MARK: Rule 4: large removals wait

  test('a large removal from another device waits, and Keep Mine brings them back', () async {
    final drive = FakeDrive();
    final phone = await device(drive, 'phone'), pad = await device(drive, 'pad');
    for (var id = 1; id <= 20; id++) {
      phone.database.upsertWork(galleryId: id, title: '$id');
    }
    await phone.run();
    await pad.run();
    await phone.run();

    for (var id = 1; id <= 12; id++) {
      pad.database.deleteWork(id);
    }
    await pad.run();
    expect(pad.sync.hold, const LibrarySyncHold.outgoing(12), reason: 'Twelve of twenty gone here waits before going out');
    expect(pad.sync.status, L10n.text('Waiting for your answer. Nothing is synced until then.'));
    expect(document(drive, pad).changes.values.where((change) => change.deleted), isEmpty, reason: 'Nothing was sent');
    pad.sync.engine.accept(LibrarySyncAnswer.removeOnOtherDevices);
    await pad.run();
    expect(pad.sync.hold, isNull);

    await phone.run();
    expect(phone.sync.hold, const LibrarySyncHold.incoming(12));
    expect(phone.works(), hasLength(20), reason: 'Nothing is removed while it waits');
    await phone.sync.answer(LibrarySyncAnswer.keepMine);
    await pad.run();
    expect(phone.works(), hasLength(20));
    expect(pad.works(), hasLength(20), reason: 'Keep Mine brings them back on the other device too');
    expect(phone.sync.hold, isNull);
    expect(pad.sync.hold, isNull);
  });

  test('Remove Them backs up first and applies, and small removals never ask', () async {
    final drive = FakeDrive();
    final phone = await device(drive, 'phone'), pad = await device(drive, 'pad');
    for (var id = 1; id <= 20; id++) {
      phone.database.upsertWork(galleryId: id, title: '$id');
    }
    await phone.run();
    await pad.run();

    for (var id = 1; id <= 3; id++) {
      pad.database.deleteWork(id);
    }
    await pad.run();
    await phone.run();
    expect(pad.sync.hold, isNull);
    expect(phone.sync.hold, isNull);
    expect(phone.works(), hasLength(17), reason: 'A few removals go through without asking');

    for (var id = 4; id <= 15; id++) {
      pad.database.deleteWork(id);
    }
    await pad.run();
    await pad.sync.answer(LibrarySyncAnswer.removeOnOtherDevices);
    await phone.run();
    expect(phone.sync.hold, const LibrarySyncHold.incoming(12));
    var backedUp = false;
    await phone.sync.answer(
      LibrarySyncAnswer.removeThem,
      backUp: () async {
        expect(phone.works(), hasLength(17), reason: 'The backup holds what is about to go');
        backedUp = true;
      },
    );
    expect(backedUp, isTrue);
    expect(phone.works(), [16, 17, 18, 19, 20]);
  });

  test('an emptied library waits, and Bring Them Back restores it from the record', () async {
    final drive = FakeDrive();
    final phone = await device(drive, 'phone'), pad = await device(drive, 'pad');
    for (var id = 1; id <= 15; id++) {
      phone.database.upsertWork(galleryId: id, title: '$id');
    }
    await phone.run();
    await pad.run();

    for (var id = 1; id <= 15; id++) {
      phone.database.deleteWork(id);
    }
    await phone.run();
    expect(phone.sync.hold, const LibrarySyncHold.outgoing(15));
    await pad.run();
    expect(pad.works(), hasLength(15), reason: 'The other device never heard of it');
    await phone.sync.answer(LibrarySyncAnswer.bringThemBack);
    expect(phone.sync.hold, isNull);
    expect(phone.works(), hasLength(15), reason: 'Put back from the record');
    await pad.run();
    expect(pad.works(), hasLength(15));
  });

  test('a restore on this device is its own answer', () async {
    final drive = FakeDrive();
    final phone = await device(drive, 'phone'), pad = await device(drive, 'pad');
    for (var id = 1; id <= 15; id++) {
      phone.database.upsertWork(galleryId: id, title: '$id');
    }
    await phone.run();
    await pad.run();

    // What a restore of an older backup leaves: fewer works, and the marker.
    for (var id = 1; id <= 14; id++) {
      phone.database.deleteWork(id);
    }
    phone.preferences.defaults.set(LibraryDriveSync.replacedKey, unixSeconds());
    phone.sync.libraryRestored();
    await phone.run();
    expect(phone.sync.hold, isNull, reason: 'The person chose the restore');
    expect(phone.preferences.defaults.object(LibraryDriveSync.replacedKey), isNull, reason: 'Recorded once');
    await pad.run();
    expect(pad.sync.hold, const LibrarySyncHold.incoming(14), reason: 'The other device still asks');
  });

  // MARK: Rule 5: a pass never half-applies

  test("an interrupted apply is finished at the next launch, keeping the other device's clocks", () async {
    final drive = FakeDrive();
    final phone = await device(drive, 'phone'), pad = await device(drive, 'pad');
    await phone.run();
    for (var id = 1; id <= 5; id++) {
      pad.database.upsertWork(galleryId: id, title: '$id');
    }
    await pad.run();

    phone.sync.engine.beforeApply = () => throw StateError('Killed');
    await phone.run();
    expect(phone.works(), isEmpty, reason: 'Stopped before the apply');
    expect(phone.ledger().applying, isNotEmpty, reason: 'The record was saved ahead of the apply');

    // The app starts again: a new sync object reads the saved record.
    final again = phone.relaunched();
    await again.synchronize();
    expect(phone.works(), [1, 2, 3, 4, 5]);
    final ledger = phone.ledger();
    expect(ledger.applying, isNull);
    final works = ledger.changes.values.where((change) => change.row.table == 'manga.works');
    expect(works, hasLength(5));
    for (final change in works) {
      expect(change.device, pad.sync.device, reason: "Still the pad's edits, with the pad's clocks");
    }
  });

  test('a row this version cannot read is skipped, the rest applies, and it is passed on', () async {
    final drive = FakeDrive();
    final phone = await device(drive, 'phone');
    final source = await device(drive, 'source', connect: false);
    source.database.upsertWork(galleryId: 77, title: 'Fine');
    final adapter = LibrarySyncAdapter(
      manga: source.database,
      booru: source.sync.booru,
      mangaDefaults: source.preferences.defaults,
      booruDefaults: source.preferences.booruDefaults,
    );
    final work = adapter.snapshot().values.firstWhere((row) => row.table == 'manga.works');
    final unreadable = [
      LibrarySyncRow(
        table: 'booru.servers',
        values: {
          'id': const SyncValue.text('https://images.invalid'),
          'payload': SyncValue.blob(utf8.encode('not a server')),
          'position': const SyncValue.integer(0),
        },
      ),
      // A payload that cannot be cleaned of media is passed on as it came.
      LibrarySyncRow(
        table: 'booru.favorites',
        values: {
          'server_id': const SyncValue.text('https://images.invalid'),
          'post_id': const SyncValue.integer(5),
          'payload': SyncValue.blob(utf8.encode('not a post')),
        },
      ),
      // A preference value that is not a property list.
      LibrarySyncRow(table: 'preferences.manga', values: {'key': const SyncValue.text('app_theme'), 'value': SyncValue.blob(utf8.encode('not a plist'))}),
    ];
    final newer = LibrarySyncDocument(
      changes: {
        for (final row in [work, ...unreadable]) row.key: LibrarySyncChange(row: row, timestamp: 100, device: 'newer', deleted: false),
      },
    );
    drive.files['newer'] = ('library-newer.json', newer.encode(), 1);
    await phone.run();
    expect(phone.database.getWork(77), isNotNull);
    expect(phone.sync.status, L10n.text('Google Drive Sync On'), reason: 'The pass finished');
    expect(phone.preferences.defaults.object('app_theme'), isNull);
    final passed = document(drive, phone).changes;
    for (final row in unreadable) {
      expect(passed[row.key]?.row, row, reason: '${row.table} is passed on unchanged');
    }
  });

  // MARK: Migration

  test('the record Drive kept for the account is adopted once and the old records go', () async {
    final drive = FakeDrive();
    final phone = await device(drive, 'phone');
    phone.database.upsertWork(galleryId: 5, title: 'Five');
    await phone.run();
    final earlier = phone.ledger();
    // As an earlier version left it: one record per Google account, none per device.
    final account = sha256.convert(utf8.encode(phone.backend.accountID)).toString();
    final legacy = File('${phone.directory.path}/drive-sync-$account.json');
    File('${phone.directory.path}/${LibrarySyncEngine.ledgerName}').renameSync(legacy.path);
    final other = File('${phone.directory.path}/drive-sync-${sha256.convert(utf8.encode('another'))}.json')..writeAsStringSync('{}');

    final upgraded = phone.relaunched();
    await upgraded.synchronize();
    expect(changesEquality.equals(phone.ledger().changes, earlier.changes), isTrue, reason: 'Nothing is re-stamped');
    expect(legacy.existsSync(), isFalse);
    expect(other.existsSync(), isFalse, reason: "Another account's old record never comes back either");
  });

  test('a replacement removes only rows this device held', () {
    final held = LibrarySyncRow(table: 'manga.works', values: {'gallery_id': const SyncValue.integer(1), 'title': const SyncValue.text('Held')});
    final received = LibrarySyncRow(table: 'manga.works', values: {'gallery_id': const SyncValue.integer(2), 'title': const SyncValue.text('Not applied')});
    final ledger = LibrarySyncLedger(
      changes: {
        held.key: LibrarySyncChange(row: held, timestamp: 1, device: 'here', deleted: false),
        received.key: LibrarySyncChange(row: received, timestamp: 1, device: 'newer', deleted: false),
      },
      baseline: {held.key: held},
    );
    ledger.captureReplacement(const {}, device: 'here', at: 10);
    expect(ledger.changes[held.key]?.deleted, isTrue);
    expect(ledger.changes[received.key]?.deleted, isFalse, reason: 'A row received but never put in place is not this device’s to remove');
  });

  test('large means at least ten and the share', () {
    expect(LibrarySyncEngine.isLarge(9, 9, share: 4), isFalse);
    expect(LibrarySyncEngine.isLarge(10, 40, share: 4), isTrue);
    expect(LibrarySyncEngine.isLarge(10, 41, share: 4), isFalse);
    expect(LibrarySyncEngine.isLarge(10, 20, share: 2), isTrue);
    expect(LibrarySyncEngine.isLarge(10, 21, share: 2), isFalse);
  });

  test('the document is unchanged in format: per-device name and version 1', () async {
    final drive = FakeDrive();
    final phone = await device(drive, 'phone');
    phone.database.upsertWork(galleryId: 9, title: 'Nine');
    await phone.run();
    final (name, data, _) = drive.files.values.single;
    expect(name, 'library-${phone.sync.device}.json');
    final json = decodeJsonObject(Uint8List.fromList(data));
    expect(json.keys.toSet(), {'version', 'changes'});
    expect(json['version'], 1);
  });
}
