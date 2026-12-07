import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../support/document_files.dart';
import '../support/swift_json.dart';
import '../sync/taste_drive_sync.dart';
import 'backup_container.dart';
import 'backup_retention.dart';
import 'backup_vault.dart';
import 'update_backup.dart';

enum BackupDownload {
  /// The file is on this device.
  onDevice,
  downloading,

  /// Only in Google Drive; restoring or exporting downloads it first.
  inCloud,
}

/// One backup, wherever it is kept.
class BackupItem {
  const BackupItem({
    required this.id,
    required this.kind,
    required this.createdAt,
    required this.dataVersion,
    required this.dataBuild,
    required this.appVersion,
    required this.appBuild,
    required this.size,
    required this.deviceID,
    required this.deviceName,
    required this.isThisDevice,
    required this.keep,
    required this.choice,
    required this.places,
    required this.download,
  });

  /// The file name; the same backup in two vaults is one item.
  final String id;
  final BackupKind kind;
  final DateTime createdAt;

  /// The version that last wrote the data; null when unknown (the update from a version without backups).
  final String? dataVersion;
  final String? dataBuild;

  /// The version that made the backup; read from the file once it is on this device, else null.
  final String? appVersion;
  final String? appBuild;
  final int size;
  final String deviceID;

  /// The making device's name; read from the file once it is on this device, else null.
  final String? deviceName;
  final bool isThisDevice;

  /// How it is kept now: always (outside the limit), longer, or ordinary.
  final BackupKeep keep;

  /// What the person chose for it, on any device; `automatic` leaves it to the rules.
  final BackupKeepChoice choice;
  final Set<BackupPlace> places;
  final BackupDownload download;
}

/// What the Automatic Backups screen shows and does. Every vault is merged into one list.
class AutomaticBackups extends ChangeNotifier {
  AutomaticBackups({required this.setup, required this.databases, this.drive, this.flushPreferences}) : _local = LocalBackupVault(setup.vault) {
    _pendingRestore = UpdateBackup.pendingRestore(setup);
  }

  final BackupSetup setup;

  /// The open databases, read when a manual or safety backup is made.
  final OpenDatabases Function() databases;

  /// The Google Drive vault, where Drive sync is configured; null elsewhere.
  final BackupVault? drive;

  /// Writes pending preference changes to the store first (`AppPreferences.flush`), so a snapshot has them.
  final Future<void> Function()? flushPreferences;
  final LocalBackupVault _local;

  /// The size retention keeps all backups under.
  static const limit = BackupRetention.limit;

  List<BackupItem> _items = [];
  bool _driveAvailable = false;
  bool _keepInDrive = true;
  bool _backsUpPeriodically = true;

  /// Set once the launch pass has packed what the launch step staged: an automatic backup
  /// before that would sit beside the update backup of the same moment.
  bool _launched = false;
  BackupFailure? _lastFailure;
  BackupRestoreReport? _lastRestore;
  PendingBackupRestore? _pendingRestore;
  Future<void> _queue = Future.value();
  int _running = 0;
  final _details = <String, BackupManifest>{};

  /// The newest keep choice of any device for each backup; `automatic` left out.
  var _choices = <String, BackupKeepChoice>{};

  /// Whether every device's keep list in Drive could be read in the last pass. Without them, a backup another
  /// device keeps always could look ordinary here, so nothing is deleted from Drive.
  bool _driveChoicesKnown = false;

  /// Every backup, newest first.
  List<BackupItem> get items => List.unmodifiable(_items);

  /// All backups that count toward the limit, each counted once. Always-kept backups do not.
  int get totalSize => _items.where((item) => item.keep != BackupKeep.always).fold(0, (sum, item) => sum + item.size);

  /// The backups kept always, outside the limit.
  int get alwaysKeptSize => _items.where((item) => item.keep == BackupKeep.always).fold(0, (sum, item) => sum + item.size);

  /// Whether Google Drive can hold backups now (configured and signed in).
  bool get driveAvailable => _driveAvailable;

  /// Copies new backups to Google Drive when on (the default). Independent of library sync. Every
  /// backup also stays on this device either way.
  bool get keepInDrive => _keepInDrive;

  /// Backs up every few days while the app is used (the default), as well as before updates.
  bool get backsUpPeriodically => _backsUpPeriodically;

  /// The last backup before an update that could not be made. A restore that rolled back is [lastRestore], not this.
  BackupFailure? get lastFailure => _lastFailure;

  /// How the last restore went, from the launch that applied it.
  BackupRestoreReport? get lastRestore => _lastRestore;

  /// A restore waiting for the app to be closed and opened again.
  PendingBackupRestore? get pendingRestore => _pendingRestore;

  /// Whether an action or background pass is running.
  bool get isWorking => _running > 0;

  // MARK: Actions

  /// Turns the Drive copy on or off; turning it on copies what is already there.
  Future<void> setKeepInDrive(bool value) async {
    _keepInDrive = value;
    notifyListeners();
    await setup.preferences.set(UpdateBackup.keepInDriveKey, value);
    if (value) {
      await _quietly(
        () => _serial(() async {
          await _syncWithDrive();
          await _reload();
        }),
      );
    }
  }

  /// Turns the automatic backup every few days on or off.
  Future<void> setBacksUpPeriodically(bool value) async {
    _backsUpPeriodically = value;
    notifyListeners();
    await setup.preferences.set(UpdateBackup.periodicKey, value);
    if (value) await backUpIfDue();
  }

  /// Makes the automatic backup when the last one from this device is [BackupRetention.periodicInterval]
  /// old, as when the app comes back after days in the background.
  Future<void> backUpIfDue() => _quietly(
    () => _serial(() async {
      final name = await _periodicBackupIfDue();
      if (name == null) return;
      await _syncWithDrive();
      await _applyRetention(keeping: {name});
      await _reload();
    }),
  );

  /// Packs what the launch step staged, copies backups to Drive and applies retention. Runs once the app is up.
  Future<void> afterLaunch() => _quietly(
    () => _serial(() async {
      await _loadSettings();
      final packed = <String>{};
      for (final snapshot in UpdateBackup.stagedSnapshots(setup)) {
        try {
          packed.add((await UpdateBackup.pack(snapshot, setup: setup)).manifest.fileName);
        } on Object catch (error) {
          await UpdateBackup.recordFailure(setup, error is BackupError ? error.message : '$error');
          // A snapshot that can never be packed would fail on every launch.
          if (error == BackupError.tooLarge && snapshot.existsSync()) snapshot.deleteSync(recursive: true);
        }
      }
      // Files of a pass cut off earlier; a staged restore stays.
      if (setup.work.existsSync()) setup.work.deleteSync(recursive: true);
      if (setup.restore.existsSync()) {
        for (final entity in setup.restore.listSync()) {
          if (entity is Directory && entity.uri.pathSegments.where((part) => part.isNotEmpty).last.startsWith('incoming-')) entity.deleteSync(recursive: true);
        }
      }
      _lastFailure = await UpdateBackup.lastFailure(setup);
      _launched = true;
      await _resetDriveTasteIfAsked();
      final periodic = await _periodicBackupIfDue();
      await _syncWithDrive();
      await _applyRetention(keeping: {...packed, ?periodic});
      await _reload();
    }),
  );

  /// Reads the list again and applies retention, as when the screen opens.
  Future<void> refresh() => _quietly(
    () => _serial(() async {
      await _loadSettings();
      await _resetDriveTasteIfAsked();
      await _syncWithDrive();
      await _applyRetention(keeping: const {});
      await _reload();
    }),
  );

  /// Backs up the open databases now (kind `manual`).
  Future<void> backUpNow() => _serial(() async {
    final name = await _backUp(BackupKind.manual);
    await _syncWithDrive();
    await _applyRetention(keeping: {name});
    await _reload();
  });

  /// Checks the backup, backs up the current data (kind `safety`) and stages the restore for the next
  /// launch. Nothing changes until then.
  Future<void> restore(BackupItem item) => _serial(() async {
    final file = await _fetch(item);
    try {
      final (:folder, :manifest) = await UpdateBackup.prepareRestore(file, setup: setup);
      final String safety;
      try {
        safety = await _backUp(BackupKind.safety);
      } on Object {
        if (folder.existsSync()) folder.deleteSync(recursive: true);
        throw BackupError.safetyBackupFailed;
      }
      await UpdateBackup.stageRestore(folder, manifest: manifest, setup: setup);
      _pendingRestore = UpdateBackup.pendingRestore(setup);
      await _syncWithDrive();
      await _applyRetention(keeping: {safety, item.id});
      await _reload();
    } finally {
      _discard(file.parent);
    }
  });

  /// Starts over with empty libraries and settings, applied at the next launch like a restore. The data as it is
  /// now is backed up first and kept longer, so it can always be restored. With library sync on, the first sync
  /// afterwards sends the empty library as the newest state, so the other devices follow, and the taste history in
  /// Drive is removed. Backups in Drive stay.
  Future<void> startFresh() => _serial(() async {
    final name = await _backUp(BackupKind.manual);
    await _mark(name, BackupKeepChoice.long);
    await UpdateBackup.stageFreshStart(setup);
    _pendingRestore = UpdateBackup.pendingRestore(setup);
    await _syncWithDrive();
    await _applyRetention(keeping: {name});
    await _reload();
  });

  /// Removes everything TEGNAL keeps in Google Drive, for every device of the account: the synced library, taste
  /// history, every backup and keep list. New backups stay on this device (Keep in Google Drive goes off); the
  /// backups and data on this device are not touched. The caller turns library sync off first and resets its
  /// record after (`LibraryDriveSync.forgetDriveData`), so turning sync on later joins (rule 2).
  Future<void> eraseDrive() => _serial(() async {
    final drive = this.drive;
    if (drive == null || !await drive.available()) throw BackupError.unavailable;
    _keepInDrive = false;
    notifyListeners();
    await setup.preferences.set(UpdateBackup.keepInDriveKey, false);
    await drive.eraseAppData();
    await _reload();
  });

  /// Drops the staged restore; the data stays as it is.
  void cancelPendingRestore() {
    UpdateBackup.cancelPendingRestore(setup);
    _pendingRestore = UpdateBackup.pendingRestore(setup);
    notifyListeners();
  }

  /// Deletes the backup from every vault holding it, protected or not.
  Future<void> delete(BackupItem item) => _serial(() async {
    await _local.delete(item.id);
    if (item.places.contains(BackupPlace.drive)) await drive?.delete(item.id);
    await _reload();
  });

  /// Sets how a backup is kept. The choice goes to this device's keep list, here and in Drive, so every
  /// device keeps the backup the same way; the newest choice of any device wins.
  Future<void> setKeep(BackupItem item, BackupKeepChoice choice) => _serial(() async {
    await _mark(item.id, choice);
    await _applyRetention(keeping: const {});
    await _reload();
  });

  /// Writes a keep choice to this device's list, here and, with Keep in Google Drive on, in Drive. Runs inside [_serial].
  Future<void> _mark(String name, BackupKeepChoice choice) async {
    final own = await _ownKeepList();
    final now = setup.now();
    final updated = BackupKeepList(device: own.device, updatedAt: now, marks: {...own.marks, name: BackupKeepMark(keep: choice, at: now)});
    await _local.writeKeepList(updated);
    final drive = this.drive;
    try {
      if (_keepInDrive && drive != null && await drive.available()) await drive.writeKeepList(updated);
    } on Object catch (error) {
      debugPrint('Backup keep list not sent to Drive: $error');
    }
    await _syncKeepLists();
  }

  /// After a fresh start with library sync on, the taste history in Drive goes too, once Drive can be reached.
  /// Runs inside [_serial].
  Future<void> _resetDriveTasteIfAsked() async {
    if (await setup.preferences.get(UpdateBackup.cloudTasteResetKey) != true) return;
    final drive = this.drive;
    try {
      if (drive == null || !await drive.available()) return;
      await drive.eraseAppData(folder: DriveTasteFolder.folderName);
      await setup.preferences.set(UpdateBackup.cloudTasteResetKey, null);
    } on Object catch (error) {
      debugPrint('Taste history in Drive not removed yet: $error');
    }
  }

  /// A local copy of the backup, downloading it first if needed. The caller deletes the copy's folder
  /// ([File.parent]) when done.
  Future<File> export(BackupItem item) => _serial(() async {
    final copy = await _fetch(item);
    return copy;
  });

  /// Asks where to save the backup (the system "create document" screen) and writes it there.
  /// False when the person cancels.
  Future<bool> exportToFile(BackupItem item, {DocumentFiles files = const DocumentFiles()}) async {
    final copy = await export(item);
    try {
      return await files.createDocument(name: item.id, source: copy, mimeType: 'application/octet-stream');
    } finally {
      _discard(copy.parent);
    }
  }

  /// Asks for a backup file (the system "open document" screen) and adds it to the list. Null when
  /// the person cancels.
  Future<BackupItem?> importFromFile({DocumentFiles files = const DocumentFiles()}) async {
    final picked = await files.openDocument();
    if (picked == null) return null;
    try {
      return await importFile(picked);
    } finally {
      if (picked.existsSync()) picked.deleteSync();
    }
  }

  /// Checks a backup file chosen by the person and adds it to the list. The file itself is left as it is.
  Future<BackupItem?> importFile(File source) => _serial(() async {
    // Checked before a byte is copied.
    if (source.lengthSync() > BackupContainer.fileLimit) throw BackupError.tooLarge;
    final folder = Directory('${setup.work.path}/import-${uuidString()}')..createSync(recursive: true);
    try {
      final copy = await source.copy('${folder.path}/import.${BackupName.fileExtension}');
      final archive = BackupArchive.open(copy);
      if (archive.manifest.platform != setup.platform) throw BackupError.otherPlatform;
      archive.requireLibrary();
      await UpdateBackup.checkOnly(archive);
      final name = archive.manifest.fileName;
      if (!_items.any((item) => item.id == name)) {
        await _local.add(copy, name);
        _details[name] = archive.manifest;
      }
      await _syncWithDrive();
      await _applyRetention(keeping: {name});
      await _reload();
      return _items.where((item) => item.id == name).firstOrNull;
    } finally {
      _discard(folder);
    }
  });

  /// Hides the note about how the last restore went.
  Future<void> dismissRestoreReport() async {
    await setup.preferences.set(UpdateBackup.restoreReportKey, null);
    _lastRestore = null;
    notifyListeners();
  }

  /// Hides the failure note.
  Future<void> dismissFailure() async {
    await setup.preferences.set(UpdateBackup.failureKey, null);
    _lastFailure = null;
    notifyListeners();
  }

  // MARK: Work

  /// One action at a time; each waits for the one before it.
  Future<T> _serial<T>(Future<T> Function() work) {
    final run = _queue.then((_) async {
      _running += 1;
      notifyListeners();
      try {
        return await work();
      } finally {
        _running -= 1;
        notifyListeners();
      }
    });
    _queue = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _quietly(Future<void> Function() work) async {
    try {
      await work();
    } on Object catch (error) {
      debugPrint('Backup pass failed: $error');
    }
  }

  void _discard(Directory folder) {
    try {
      if (folder.existsSync()) folder.deleteSync(recursive: true);
    } on FileSystemException {
      // A leftover temporary folder is cleared after the next launch.
    }
  }

  Future<void> _loadSettings() async {
    final saved = await setup.preferences.get(UpdateBackup.keepInDriveKey);
    _keepInDrive = saved is bool ? saved : true;
    final periodic = await setup.preferences.get(UpdateBackup.periodicKey);
    _backsUpPeriodically = periodic is bool ? periodic : true;
  }

  /// The automatic backup, when it is on and due: the newest backup this device made, of any
  /// kind, is at least [BackupRetention.periodicInterval] old, and the libraries changed since then. Runs inside [_serial].
  Future<String?> _periodicBackupIfDue() async {
    if (!_launched || !_backsUpPeriodically || UpdateBackup.pendingRestore(setup) != null) return null;
    final now = setup.now();
    DateTime? newest;
    for (final file in await _files()) {
      final name = BackupName.tryParse(file.name);
      if (name == null || name.deviceID != setup.device.id) continue;
      if (newest == null || name.createdAt.isAfter(newest)) newest = name.createdAt;
    }
    final changed = librariesChanged(setup.dataFolder);
    // A device with no backup yet is backed up once it holds a library; after that, only libraries that changed.
    if (changed == null) return null;
    if (newest != null && (now.difference(newest) < BackupRetention.periodicInterval || !changed.isAfter(newest))) return null;
    try {
      return await _backUp(BackupKind.periodic);
    } on Object catch (error) {
      await UpdateBackup.recordFailure(setup, error is BackupError ? error.message : '$error');
      _lastFailure = await UpdateBackup.lastFailure(setup);
      return null;
    }
  }

  /// When either library was last written, from its database files; null when there is none.
  static DateTime? librariesChanged(Directory folder) {
    DateTime? latest;
    for (final name in BackupEntry.databases) {
      for (final suffix in ['', '-wal']) {
        final file = File('${folder.path}/$name$suffix');
        if (!file.existsSync()) continue;
        final modified = file.lastModifiedSync();
        if (latest == null || modified.isAfter(latest)) latest = modified;
      }
    }
    return latest;
  }

  Future<String> _backUp(BackupKind kind) async {
    // A preference set a moment ago reaches the store asynchronously.
    await flushPreferences?.call();
    final folder = await UpdateBackup.takeSnapshot(setup, kind: kind, dataVersion: setup.appVersion, dataBuild: setup.appBuild, databases: databases());
    return (await UpdateBackup.pack(folder, setup: setup)).manifest.fileName;
  }

  Future<File> _fetch(BackupItem item) async {
    final folder = Directory('${setup.work.path}/fetch-${uuidString()}');
    if (item.places.contains(BackupPlace.local)) return _local.fetch(item.id, folder);
    final drive = this.drive;
    if (drive == null) throw BackupError.unavailable;
    return drive.fetch(item.id, folder);
  }

  /// Every backup is kept on this device, and in Drive too when Keep in Google Drive is on. A backup in
  /// Drive that this device lacks (from another device or from before a reinstall) is downloaded here;
  /// a backup made here is copied to Drive and stays here. A backup this device once saw in Drive is
  /// not sent back after it was deleted there.
  Future<void> _syncWithDrive() async {
    final drive = this.drive;
    try {
      if (drive == null || !await drive.available()) {
        await _syncKeepLists();
        return;
      }
      final remote = await drive.list();
      final remoteNames = {for (final file in remote) file.name};
      final saved = await setup.preferences.get(UpdateBackup.inDriveKey);
      final seen = {if (saved is List) ...saved.cast<String>(), ...remoteNames};
      final localNames = {for (final file in await _local.list()) file.name};
      for (final file in remote) {
        if (localNames.contains(file.name) || file.size > DriveBackupVault.sizeLimit) continue;
        final folder = Directory('${setup.work.path}/pull-${uuidString()}');
        try {
          await _local.add(await drive.fetch(file.name, folder), file.name);
          localNames.add(file.name);
        } on Object catch (error) {
          debugPrint('Backup not copied from Drive: $error');
        } finally {
          if (folder.existsSync()) folder.deleteSync(recursive: true);
        }
      }
      if (_keepInDrive) {
        for (final name in localNames.difference(seen)) {
          try {
            await drive.add(File('${_local.folder.path}/$name'), name);
            seen.add(name);
          } on Object catch (error) {
            debugPrint('Backup not copied to Drive: $error');
          }
        }
      }
      // Names that are gone from both places need no memory.
      final present = {...localNames, ...remoteNames};
      await setup.preferences.set(UpdateBackup.inDriveKey, (seen.intersection(present).toList()..sort()));
      await _syncKeepLists(present: present);
    } on Object catch (error) {
      debugPrint('Backup Drive sync failed: $error');
    }
  }

  /// This device's keep list as it was last written here.
  Future<BackupKeepList> _ownKeepList() async =>
      (await _local.keepLists()).lists.where((list) => list.device == setup.device.id).firstOrNull ??
      BackupKeepList(device: setup.device.id, updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true), marks: const {});

  /// Every device's keep list is kept here and in Drive, the newer of the two copies winning, and the choices
  /// are merged from them. With [present] (every backup in either place), this device's choices for backups
  /// that are gone are dropped.
  Future<void> _syncKeepLists({Set<String>? present}) async {
    final lists = <String, BackupKeepList>{};
    for (final list in (await _local.keepLists()).lists) {
      final known = lists[list.device];
      if (known == null || list.updatedAt.isAfter(known.updatedAt)) lists[list.device] = list;
    }
    final own = lists[setup.device.id];
    if (present != null && own != null) {
      final kept = {
        for (final MapEntry(:key, :value) in own.marks.entries)
          if (present.contains(key)) key: value,
      };
      if (kept.length != own.marks.length) {
        final pruned = BackupKeepList(device: own.device, updatedAt: setup.now(), marks: kept);
        await _local.writeKeepList(pruned);
        lists[own.device] = pruned;
      }
    }
    _driveChoicesKnown = false;
    final drive = this.drive;
    try {
      if (drive != null && await drive.available()) {
        final remote = await drive.keepLists();
        final remoteByDevice = <String, BackupKeepList>{};
        for (final list in remote.lists) {
          final known = remoteByDevice[list.device];
          if (known == null || list.updatedAt.isAfter(known.updatedAt)) remoteByDevice[list.device] = list;
        }
        for (final MapEntry(key: device, value: list) in remoteByDevice.entries) {
          final known = lists[device];
          if (known != null && !list.updatedAt.isAfter(known.updatedAt)) continue;
          await _local.writeKeepList(list);
          lists[device] = list;
        }
        var sent = true;
        // With Keep in Google Drive off nothing new goes to Drive, keep lists included.
        for (final MapEntry(key: device, value: list) in lists.entries) {
          if (!_keepInDrive) break;
          final known = remoteByDevice[device];
          if (known != null && !list.updatedAt.isAfter(known.updatedAt)) continue;
          try {
            await drive.writeKeepList(list);
          } on Object {
            sent = false;
          }
        }
        _driveChoicesKnown = remote.complete && sent;
      }
    } on Object catch (error) {
      debugPrint('Backup keep lists not synced with Drive: $error');
    }
    _choices = BackupKeepList.merged(lists.values);
  }

  Future<List<BackupVaultFile>> _files() async {
    final local = await _local.list();
    var remote = <BackupVaultFile>[];
    try {
      remote = await drive?.list() ?? [];
    } on Object {
      // Drive can be unreachable; the local backups still show.
    }
    return [...local, ...remote];
  }

  BackupVault? _vault(BackupPlace place) => place == BackupPlace.local ? _local : drive;

  static List<BackupRetentionItem> _candidates(List<BackupVaultFile> files) => [
    for (final file in files)
      if (BackupName.tryParse(file.name) case final name?)
        BackupRetentionItem(name: file.name, size: file.size, device: name.deviceID, kind: name.kind, date: name.createdAt),
  ];

  /// Thins the automatic backups as they age, then removes backups while all together are over the limit.
  Future<void> _applyRetention({required Set<String> keeping}) async {
    final files = await _files();
    final now = setup.now();
    final candidates = _candidates(files);
    final thinned = BackupRetention.thinned(candidates, now: now, keeping: keeping, choices: _choices);
    final rest = candidates.where((item) => !thinned.contains(item.name)).toList();
    for (final name in [...thinned, ...BackupRetention.expired(rest, keeping: keeping, now: now, choices: _choices)]) {
      for (final file in files.where((file) => file.name == name && (file.place == BackupPlace.local || _driveChoicesKnown))) {
        try {
          await _vault(file.place)?.delete(name);
        } on Object catch (error) {
          debugPrint('Backup not deleted: $error');
        }
      }
    }
  }

  Future<void> _reload() async {
    try {
      _driveAvailable = await drive?.available() ?? false;
    } on Object {
      _driveAvailable = false;
    }
    final files = await _files();
    // Version and device name come from the file's head, read once for each file on this device.
    for (final file in files) {
      if (!file.downloaded || _details.containsKey(file.name)) continue;
      final detail = await _vault(file.place)?.manifest(file.name);
      if (detail != null) _details[file.name] = detail;
    }
    final byName = <String, List<BackupVaultFile>>{};
    for (final file in files) {
      byName.putIfAbsent(file.name, () => []).add(file);
    }
    final keep = BackupRetention.keep(_candidates(files), choices: _choices, now: setup.now());
    final items = <BackupItem>[];
    for (final MapEntry(key: name, value: copies) in byName.entries) {
      final parsed = BackupName.tryParse(name);
      if (parsed == null) continue;
      final detail = _details[name];
      final download = copies.any((copy) => copy.downloaded)
          ? BackupDownload.onDevice
          : copies.any((copy) => copy.downloading)
          ? BackupDownload.downloading
          : BackupDownload.inCloud;
      items.add(
        BackupItem(
          id: name,
          kind: parsed.kind,
          createdAt: parsed.createdAt,
          dataVersion: parsed.dataVersion,
          dataBuild: parsed.dataBuild,
          appVersion: detail?.appVersion,
          appBuild: detail?.appBuild,
          size: copies.map((copy) => copy.size).reduce((a, b) => a > b ? a : b),
          deviceID: parsed.deviceID,
          deviceName: detail?.device.name,
          isThisDevice: parsed.deviceID == setup.device.id,
          keep: keep[name] ?? BackupKeep.ordinary,
          choice: _choices[name] ?? BackupKeepChoice.automatic,
          places: {for (final copy in copies) copy.place},
          download: download,
        ),
      );
    }
    items.sort((a, b) {
      final byDate = b.createdAt.compareTo(a.createdAt);
      return byDate != 0 ? byDate : b.id.compareTo(a.id);
    });
    _items = items;
    _lastFailure = await UpdateBackup.lastFailure(setup);
    _lastRestore = await UpdateBackup.lastRestore(setup);
    _pendingRestore = UpdateBackup.pendingRestore(setup);
  }
}
