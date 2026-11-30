import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_fixture_source.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/fixture_content_source.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/support/swift_json.dart';
import 'package:tegnal/core/sync/library_drive_sync.dart';
import 'package:tegnal/core/sync/taste_drive_sync.dart';
import 'package:tegnal/core/taste/taste_controller.dart';
import 'package:tegnal/core/taste/taste_fixtures.dart';
import 'package:tegnal/core/taste/taste_models.dart';
import 'package:tegnal/core/taste/taste_store.dart';
import 'package:tegnal/core/taste/taste_sync.dart';

/// One Google account's Drive: a tree of folders and files; nothing contacts Google.
class _Drive {
  final nodes = <String, ({String name, String parent, Uint8List? data, int revision})>{};
  var _next = 0;
  var downloads = 0;
  var uploads = 0;

  String add(String parent, String name, Uint8List? data) {
    final id = 'node-${++_next}';
    nodes[id] = (name: name, parent: parent, data: data, revision: _next);
    return id;
  }

  void delete(String id) {
    for (final child in [
      for (final MapEntry(:key, :value) in nodes.entries)
        if (value.parent == id) key,
    ]) {
      delete(child);
    }
    nodes.remove(id);
  }

  Iterable<MapEntry<String, ({String name, String parent, Uint8List? data, int revision})>> children(String parent) =>
      nodes.entries.where((entry) => entry.value.parent == parent);

  /// Names under the `TasteSync` folder, as `<epoch>/<name>` for chunks.
  Set<String> tastePaths() {
    final root = nodes.entries.where((entry) => entry.value.name == DriveTasteFolder.folderName).map((entry) => entry.key).firstOrNull;
    if (root == null) return {};
    return {
      for (final MapEntry(:key, :value) in children(root))
        if (value.data != null) value.name else ...[for (final chunk in children(key)) '${value.name}/${chunk.value.name}'],
    };
  }
}

class _Backend implements DriveBackend, DriveTasteFiles {
  _Backend(this.drives);
  final Map<String, _Drive> drives;
  String accountID = 'account-1';
  bool signedIn = true;
  _Drive get drive => drives.putIfAbsent(accountID, _Drive.new);

  DriveFile _file(MapEntry<String, ({String name, String parent, Uint8List? data, int revision})> entry) => DriveFile(
    id: entry.key,
    name: entry.value.name,
    size: entry.value.data?.length ?? 0,
    modified: '${entry.value.revision}',
    isFolder: entry.value.data == null,
  );

  @override
  bool get isConfigured => true;

  @override
  Future<DriveAccount?> restore({DriveAccount? known}) async => signedIn ? DriveAccount(id: accountID, email: 'person@example.com') : null;

  @override
  Future<DriveAccount> connect() async {
    signedIn = true;
    return DriveAccount(id: accountID, email: 'person@example.com');
  }

  @override
  Future<void> disconnect() async => signedIn = false;

  @override
  Future<String> folder() async {
    final found = drive.nodes.entries.where((entry) => entry.value.name == 'TEGNAL' && entry.value.parent == '').firstOrNull;
    return found?.key ?? drive.add('', 'TEGNAL', null);
  }

  @override
  Future<List<DriveFile>> documents(String folder) async => [
    for (final entry in drive.children(folder))
      if (entry.value.data != null && entry.value.name.startsWith('library-')) _file(entry),
  ];

  @override
  Future<Uint8List> download(String fileID) async {
    drive.downloads += 1;
    return drive.nodes[fileID]!.data!;
  }

  @override
  Future<String> upload(String folder, String name, Uint8List data, {String? fileID}) async {
    drive.uploads += 1;
    if (fileID != null) {
      final old = drive.nodes[fileID]!;
      drive.nodes[fileID] = (name: old.name, parent: old.parent, data: data, revision: ++drive._next);
      return fileID;
    }
    return drive.add(folder, name, data);
  }

  @override
  Future<List<DriveFile>> folders(String parent) async => [
    for (final entry in drive.children(parent))
      if (entry.value.data == null) _file(entry),
  ];

  @override
  Future<String> createFolder(String parent, String name) async => drive.add(parent, name, null);

  @override
  Future<List<DriveFile>> tasteFiles(String folder) async => [
    for (final entry in drive.children(folder))
      if (entry.value.data != null && entry.value.name.startsWith('taste-')) _file(entry),
  ];

  @override
  Future<void> deleteFile(String fileID) async => drive.delete(fileID);
}

/// One device: its own libraries and taste stores on a shared set of Drive accounts.
class _Device {
  _Device(Map<String, _Drive> drives, {bool rich = false}) : backend = _Backend(drives) {
    final booru = BooruStore.inMemory();
    BooruFixtureEnvironment.seed(booru);
    taste = TasteController(
      library: AppDatabase.inMemory(),
      images: booru,
      content: ContentEnvironment.fixture(),
      booruSource: BooruFixtureSource(delay: Duration.zero),
      comicSource: FixtureContentSource(),
      syncFolder: DriveTasteFolder(
        backend: backend,
        currentAccount: () => backend.signedIn ? DriveAccount(id: backend.accountID, email: 'person@example.com') : null,
        syncEnabled: () => syncOn,
      ),
    );
    if (rich) TasteFixtures.seedRich(database: taste.library, booru: taste.images, changeControl: taste.change);
  }

  final _Backend backend;
  late final TasteController taste;
  bool syncOn = true;

  Set<String> events(TasteMode mode) => {for (final event in taste.store(mode).events()) event.id};

  /// Passes until nothing is left to send or read, as the 60-second timer would.
  Future<void> settle() async {
    for (var pass = 0; pass < 12; pass += 1) {
      await taste.synchronize();
      if (taste.cloud.status == L10n.text('Analysis synced') && TasteMode.values.every((mode) => taste.store(mode).pending().isEmpty)) return;
    }
  }
}

void main() {
  test('two devices exchange history, settings and feed files through one Drive folder', () async {
    final drives = <String, _Drive>{};
    final phone = _Device(drives, rich: true), pad = _Device(drives);
    phone.taste.change((control) => control.excluded.add('phone-choice'));
    final clock = unixSeconds(DateTime.now());
    phone.taste.saveImpressions(phone.taste.localImpressions(TasteMode.booru)..note('s#1', authors: const ['x'], at: clock), TasteMode.booru);

    await phone.settle();
    expect(phone.taste.cloud.status, L10n.text('Analysis synced'));
    final phoneDevice = phone.taste.comics.metadata('device');
    final paths = drives['account-1']!.tastePaths();
    expect(paths, containsAll(['taste-control-$phoneDevice.json', 'taste-feed-$phoneDevice.json']));
    final chunks = paths.where((path) => path.contains('/')).toList();
    expect(chunks, isNotEmpty);
    expect(chunks.every((path) => path.startsWith('${phone.taste.control.epoch}/taste-') && path.contains('-$phoneDevice-')), isTrue);

    await pad.settle();
    expect(pad.taste.control.epoch, phone.taste.control.epoch);
    expect(pad.taste.control.excluded, contains('phone-choice'), reason: "the phone's settings arrive before anything is sent");
    expect(pad.taste.remoteFeeds().keys, [phoneDevice]);
    expect(pad.taste.impressions(TasteMode.booru).recentlyShown(clock), {'s#1'});
    for (final mode in TasteMode.values) {
      expect(pad.events(mode), containsAll(phone.events(mode)), reason: mode.name);
    }

    await phone.settle();
    for (final mode in TasteMode.values) {
      expect(phone.events(mode), pad.events(mode), reason: '${mode.name}: both devices hold every event');
    }

    // Nothing new: no chunk is read or written again, and unchanged files stay as they are.
    final drive = drives['account-1']!;
    final downloads = drive.downloads, uploads = drive.uploads;
    await phone.taste.synchronize();
    expect(drive.uploads, uploads);
    expect(drive.downloads - downloads, lessThanOrEqualTo(4), reason: 'only control and feed files are read again');

    // Chunks are immutable and each device names only its own.
    final padDevice = pad.taste.comics.metadata('device');
    expect(drive.tastePaths().where((path) => path.contains('/')).every((path) => path.contains('-$phoneDevice-') || path.contains('-$padDevice-')), isTrue);
  });

  test('turning library sync or analysis sync off stops the exchange', () async {
    final drives = <String, _Drive>{};
    final phone = _Device(drives, rich: true);
    phone.syncOn = false;
    await phone.taste.synchronize();
    expect(phone.taste.cloud.status, L10n.text('Sync Off'));
    expect(drives['account-1']?.nodes ?? const {}, isEmpty);

    phone.syncOn = true;
    phone.taste.change((control) => control.cloudEnabled = false);
    await phone.taste.synchronize();
    expect(phone.taste.cloud.status, L10n.text('Analysis sync is off'));
    final paths = drives['account-1']!.tastePaths();
    expect(paths.where((path) => path.startsWith('taste-control-')), hasLength(1), reason: 'the switch itself reaches other devices');
    expect(paths.where((path) => path.contains('/') || path.startsWith('taste-feed-')), isEmpty);

    phone.backend.signedIn = false;
    await phone.taste.synchronize();
    expect(phone.taste.cloud.status, L10n.text('Waiting for Google Drive'));
  });

  test('a different Google account starts its own analysis', () async {
    final drives = <String, _Drive>{};
    final phone = _Device(drives, rich: true);
    await phone.settle();
    final before = phone.events(TasteMode.booru);
    expect(before, isNotEmpty);

    phone.backend.accountID = 'account-2';
    await phone.settle();
    expect(phone.events(TasteMode.booru).intersection(before), isEmpty, reason: 'activity never crosses accounts');
    final second = drives['account-2']!;
    for (final MapEntry(:value) in second.nodes.entries) {
      if (value.data == null || !value.name.startsWith('taste-') || value.name.startsWith('taste-control-') || value.name.startsWith('taste-feed-')) continue;
      final chunk = TasteSyncChunk.fromJson(jsonObject(decodeJsonValue(value.data!)));
      expect(chunk.events.map((event) => event.id).toSet().intersection(before), isEmpty);
    }
    expect(drives['account-1']!.tastePaths(), isNotEmpty, reason: "the first account's files stay where they are");
  });

  test('a reset revokes the old epoch on Drive and on every device', () async {
    final drives = <String, _Drive>{};
    final phone = _Device(drives, rich: true), pad = _Device(drives);
    await phone.settle();
    await pad.settle();
    await phone.settle();
    final old = phone.taste.control.epoch;
    expect(pad.events(TasteMode.booru), isNotEmpty);

    phone.taste.reset();
    expect(phone.taste.cloud.status, L10n.text('Google Drive deletion pending'));
    await phone.settle();
    final epoch = phone.taste.control.epoch;
    expect(epoch, isNot(old));
    expect(drives['account-1']!.tastePaths().where((path) => path.startsWith('$old/')), isEmpty);

    // An offline device that missed the reset uploads into the old epoch; the next pass removes it.
    pad.backend.drive.add(
      (await pad.backend.folders(await pad.backend.folder())).firstWhere((folder) => folder.name == DriveTasteFolder.folderName).id,
      old,
      null,
    );
    await pad.settle();
    expect(pad.taste.control.epoch, epoch);
    expect(pad.events(TasteMode.booru).intersection(phone.events(TasteMode.booru)), isEmpty, reason: 'the old history is gone here too');
    expect(drives['account-1']!.tastePaths().where((path) => path.startsWith('$old/')), isEmpty);
    expect(drives['account-1']!.nodes.values.where((node) => node.name == old), isEmpty);
  });

  test('library sync passes are followed by taste sync while on', () async {
    final root = Directory.systemTemp.createTempSync('taste-drive-');
    addTearDown(() => root.deleteSync(recursive: true));
    final preferences = AppPreferences.memory();
    final backend = _Backend({});
    final sync = LibraryDriveSync(
      backend: backend,
      database: AppDatabase.inMemory(preferences: preferences),
      booru: BooruStore.inMemory(preferences: preferences),
      defaults: preferences.defaults,
      booruDefaults: preferences.booruDefaults,
      directory: root,
    );
    var passes = 0;
    sync.afterSync = () async => passes += 1;
    await sync.synchronize();
    expect(passes, 0, reason: 'sync is off until connected');
    expect(await sync.connect(), isNull);
    expect(passes, 1);
    expect(DriveTasteFolder.library(sync).account, isNotNull);
    expect(DriveTasteFolder.library(sync).enabled, isTrue);
    sync.enabled = false;
    expect(DriveTasteFolder.library(sync).enabled, isFalse);
  });
}
