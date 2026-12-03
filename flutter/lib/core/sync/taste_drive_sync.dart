import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../taste/taste_sync.dart';
import 'library_drive_sync.dart';

/// Taste-analysis sync on Google Drive, the Android stand-in for the native app's
/// `TasteSync/v1` iCloud folder. Everything lives in `TEGNAL/TasteSync`:
///
/// - `taste-control-<device>.json` and `taste-feed-<device>.json` at the top, each written
///   only by its own device;
/// - one folder per analysis epoch, named by it, holding immutable
///   `taste-<month>-<device>-<mode>-<digest>.json` chunks. A reset removes the other epochs'
///   folders in one request.
///
/// Library sync's documents and backups stay as they are; this folder is separate.
class DriveTasteFolder implements TasteCloudFolder {
  DriveTasteFolder({required this.backend, required this.currentAccount, required this.syncEnabled});

  /// The folder for library sync's account, on while library sync is.
  DriveTasteFolder.library(LibraryDriveSync sync) : this(backend: sync.backend, currentAccount: () => sync.account, syncEnabled: () => sync.enabled);

  static const folderName = 'TasteSync';

  final DriveBackend backend;

  /// The signed-in Google account, and whether library sync is on.
  final DriveAccount? Function() currentAccount;
  final bool Function() syncEnabled;

  /// The `TasteSync` folder and its epoch folders, for the account they were found in.
  String? _cachedAccount;
  String? _root;
  final _epochFolders = <String, String>{};

  DriveTasteFiles get _files => backend as DriveTasteFiles;

  @override
  bool get enabled => backend is DriveTasteFiles && backend.isConfigured && syncEnabled();

  @override
  String? get account {
    final account = currentAccount();
    return account == null ? null : sha256.convert(utf8.encode(account.id)).toString();
  }

  Future<String> _rootFolder() async {
    final account = this.account;
    if (account != _cachedAccount) {
      _cachedAccount = account;
      _root = null;
      _epochFolders.clear();
    }
    final cached = _root;
    if (cached != null) return cached;
    final parent = await backend.folder();
    // Two devices can make the folder at once; the oldest-listed one is used by everyone.
    final found = (await _files.folders(parent)).where((folder) => folder.name == folderName).toList()..sort((a, b) => a.id.compareTo(b.id));
    return _root = found.isNotEmpty ? found.first.id : await _files.createFolder(parent, folderName);
  }

  @override
  Future<TasteCloudInventory> inventory() async {
    // Each pass finds the folder again: deleting all data (or a fresh start's taste reset) removes it, and a
    // remembered ID would then point at nothing.
    _root = null;
    final root = await _rootFolder();
    final result = TasteCloudInventory();
    for (final file in await _files.tasteFiles(root)) {
      final entry = TasteCloudFile(id: file.id, name: file.name, size: file.size);
      if (file.name.startsWith('taste-control-')) {
        result.controls.add(entry);
      } else if (file.name.startsWith('taste-feed-')) {
        result.feeds.add(entry);
      }
    }
    _epochFolders.clear();
    for (final folder in await _files.folders(root)) {
      result.epochs.add(TasteCloudFile(id: folder.id, name: folder.name));
      _epochFolders.putIfAbsent(folder.name, () => folder.id);
    }
    return result;
  }

  @override
  Future<List<TasteCloudFile>> chunks(TasteCloudFile epoch) async => [
    for (final file in await _files.tasteFiles(epoch.id))
      if (!file.name.startsWith('taste-control-') && !file.name.startsWith('taste-feed-')) TasteCloudFile(id: file.id, name: file.name, size: file.size),
  ];

  @override
  Future<Uint8List> read(TasteCloudFile file) => backend.download(file.id);

  @override
  Future<void> write(String name, Uint8List data, {TasteCloudFile? existing}) async {
    await backend.upload(await _rootFolder(), name, data, fileID: existing?.id);
  }

  @override
  Future<void> add(String epoch, String name, Uint8List data) async {
    final root = await _rootFolder();
    final folder = _epochFolders[epoch] ??= await _files.createFolder(root, epoch);
    await backend.upload(folder, name, data);
  }

  @override
  Future<void> remove(TasteCloudFile file) async {
    await _files.deleteFile(file.id);
    _epochFolders.removeWhere((_, id) => id == file.id);
  }
}
