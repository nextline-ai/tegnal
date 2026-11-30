import 'package:flutter/foundation.dart';

import '../support/l10n.dart';
import '../support/swift_json.dart';
import 'taste_analyzer.dart';
import 'taste_controller.dart';
import 'taste_learning.dart';
import 'taste_models.dart';
import 'taste_store.dart';

/// One immutable batch of a mode's analysis history and reports, as the native app
/// writes its `taste-*.json` files.
class TasteSyncChunk {
  TasteSyncChunk({this.version = 1, required this.mode, required this.epoch, required this.events, List<TasteReport>? reports}) : reports = reports ?? [];
  int version;
  TasteMode mode;
  String epoch;
  List<TasteEvent> events;
  List<TasteReport> reports;

  factory TasteSyncChunk.fromJson(JsonObject json) => TasteSyncChunk(
    version: json.integer('version'),
    mode: TasteMode.values.byName(json.string('mode')),
    epoch: json.string('epoch'),
    events: json.list('events', (value) => TasteEvent.fromJson(jsonObject(value))),
    reports: json.listOrNull('reports', (value) => TasteReport.fromJson(jsonObject(value))) ?? [],
  );

  JsonObject toJson() => {
    'version': version,
    'mode': mode.name,
    'epoch': epoch,
    'events': [for (final event in events) event.toJson()],
    'reports': [for (final report in reports) report.toJson()],
  };
}

/// A simple exchange of analysis chunks, used by tests that need no account or folder.
/// The app syncs through a [TasteCloudFolder] instead.
abstract interface class TasteSyncBackend {
  /// Chunks written by other devices since the last call, and the newest settings they carry.
  Future<(List<TasteSyncChunk> chunks, TasteControl? control)> download();
  Future<void> upload(TasteSyncChunk chunk, TasteControl control);

  /// Every device's feed file (`taste-feed-<device>.json`, beside the control files). These
  /// are never history chunks: each device rewrites only its own.
  Future<List<TasteFeedFile>> downloadFeeds();
  Future<void> uploadFeed(TasteFeedFile file);
}

/// One file, or one epoch's folder, in a [TasteCloudFolder].
class TasteCloudFile {
  const TasteCloudFile({required this.id, required this.name, this.size = 0});
  final String id;
  final String name;
  final int size;
}

/// What the top of the taste folder holds (`TasteSync/v1` on iOS).
class TasteCloudInventory {
  /// `taste-control-<device>.json`: each device's settings, merged before any upload.
  final controls = <TasteCloudFile>[];

  /// `taste-feed-<device>.json`: each device's feed showings and today's picks.
  final feeds = <TasteCloudFile>[];

  /// One folder per analysis epoch, named by it, holding that epoch's immutable chunks.
  final epochs = <TasteCloudFile>[];
}

/// The account's shared taste folder (Google Drive on Android, in place of iCloud Drive).
/// Each device writes only its own control and feed files and adds immutable chunks.
abstract interface class TasteCloudFolder {
  /// Whether the library's cloud sync is on; taste sync rides on it.
  bool get enabled;

  /// A digest of the account the folder belongs to; null while no account is available.
  String? get account;

  Future<TasteCloudInventory> inventory();

  /// The chunks inside one epoch folder from [inventory].
  Future<List<TasteCloudFile>> chunks(TasteCloudFile epoch);
  Future<Uint8List> read(TasteCloudFile file);

  /// Writes this device's control or feed file at the top, replacing [existing].
  Future<void> write(String name, Uint8List data, {TasteCloudFile? existing});

  /// Adds an immutable chunk to [epoch]'s folder, making the folder when needed.
  Future<void> add(String epoch, String name, Uint8List data);

  /// Removes a file, or an epoch folder with every chunk in it.
  Future<void> remove(TasteCloudFile file);
}

/// `TasteSyncCoordinator`. Without a folder or backend it does nothing, and the screens
/// present taste sync as coming soon.
class TasteSyncCoordinator extends ChangeNotifier {
  TasteSyncCoordinator({this.backend, this.folder}) : _status = L10n.text(folder != null && folder.enabled ? 'Waiting for Google Drive' : 'Sync Off');
  final TasteSyncBackend? backend;
  final TasteCloudFolder? folder;
  String _status;
  bool syncing = false;
  String? _boundAccount;
  Set<String> _seen = {};

  /// A chunk holds at most this many events and, where it can, this many bytes.
  static const chunkEvents = 250;
  static const chunkBytes = 1024 * 1024;
  static const maximumBytes = 8 * 1024 * 1024;

  /// Chunks read in one pass; the rest follow on the next.
  static const chunksPerPass = 16;

  /// What the settings show. Sync Off whenever the library's cloud sync is off.
  String get status => folder != null && !folder!.enabled ? L10n.text('Sync Off') : _status;
  set status(String value) => _status = value;

  bool get isAvailable => backend != null || folder != null;

  void deletionPending() {
    if (!isAvailable) return;
    status = L10n.text('Google Drive deletion pending');
    notifyListeners();
  }

  Future<void> synchronize(TasteController controller) async {
    final folder = this.folder;
    if (folder != null) return _synchronizeFolder(controller, folder);
    final backend = this.backend;
    if (backend == null || syncing) return;
    if (!controller.control.cloudEnabled) {
      status = L10n.text('Analysis sync is off');
      notifyListeners();
      return;
    }
    syncing = true;
    notifyListeners();
    try {
      final (chunks, remote) = await backend.download();
      if (remote != null) controller.apply(controller.control.merged(remote), remote: true);
      for (final chunk in chunks) {
        if (chunk.version != 1) continue;
        final store = controller.store(chunk.mode);
        if (chunk.epoch != controller.control.epoch) continue;
        store.merge(chunk.events);
        for (final report in chunk.reports) {
          store.saveReport(report, uploaded: true);
        }
      }
      await _synchronizeFeeds(controller, backend);
      for (final mode in TasteMode.values) {
        final store = controller.store(mode);
        final events = store.pending();
        final reports = store.pendingReports();
        if (events.isEmpty && reports.isEmpty) continue;
        await backend.upload(TasteSyncChunk(mode: mode, epoch: controller.control.epoch, events: events, reports: reports), controller.control);
        store.acknowledge([for (final event in events) event.id]);
        store.acknowledgeReports([for (final report in reports) report.id]);
      }
      status = L10n.text('Analysis synced');
    } on Object {
      status = L10n.text('Unable to sync now. Your data is saved on this device.');
    } finally {
      syncing = false;
      notifyListeners();
    }
  }

  /// Feed showings and today's picks: read every other device's file, then write this one's
  /// when it changed.
  Future<void> _synchronizeFeeds(TasteController controller, TasteSyncBackend backend) async {
    final epoch = controller.control.epoch;
    final device = controller.comics.metadata('device') as String? ?? '';
    if (device.isEmpty) return;
    final remote = <String, TasteFeedFile>{};
    for (final file in await backend.downloadFeeds()) {
      if (file.version != 1 || file.epoch != epoch || file.device == device || file.device.isEmpty) continue;
      remote[file.device] = file;
    }
    if (controller.control.epoch != epoch) return;
    if (!mapEquals(remote, controller.remoteFeeds())) controller.setRemoteFeeds(remote);
    if (!controller.control.enabled) return;
    final file = controller.feedFile(device: device);
    final digest = tasteDigest(encodeJson(file.toJson()));
    if (controller.comics.metadata('feed-upload') == digest) return;
    await backend.uploadFeed(file);
    controller.comics.setMetadata(digest, 'feed-upload');
  }

  /// The native app's pass over its iCloud folder, on [folder]: bind the account, merge every
  /// device's control and write this one's, revoke other epochs' chunks, exchange feed files,
  /// read unseen chunks of this epoch, then add this device's pending history as new chunks.
  Future<void> _synchronizeFolder(TasteController controller, TasteCloudFolder folder) async {
    if (syncing) return;
    if (!folder.enabled) {
      notifyListeners();
      return;
    }
    final account = folder.account;
    if (account == null) {
      status = L10n.text('Waiting for Google Drive');
      notifyListeners();
      return;
    }
    syncing = true;
    notifyListeners();
    try {
      final stores = [controller.comics, controller.booru];
      final oldAccount = controller.comics.metadata('account');
      if (oldAccount is String && oldAccount != account) {
        // The library remains intact; personal activity never crosses Google accounts.
        controller.rebindAccount();
        for (final store in stores) {
          store.setMetadata(account, 'account');
        }
        _seen = {};
      } else if (oldAccount == null) {
        for (final store in stores) {
          store.setMetadata(account, 'account');
        }
      }
      if (_boundAccount != account) {
        _boundAccount = account;
        final stored = controller.comics.metadata('seen-$account');
        _seen = {if (stored is List) ...stored.whereType<String>()};
      }
      bool current() => folder.enabled && folder.account == account;

      final inventory = await folder.inventory();
      if (!current()) return;
      // Controls are always read before any data upload, including when collection is paused.
      var winner = controller.control;
      var incompleteControl = false;
      for (final file in inventory.controls) {
        try {
          if (file.size > maximumBytes) throw const FormatException();
          final control = TasteControl.fromJson(jsonObject(decodeJsonValue(await folder.read(file))));
          if (!validCloudControl(control)) {
            incompleteControl = true;
            continue;
          }
          winner = winner.merged(control);
        } on Object {
          incompleteControl = true;
        }
      }
      if (!current()) return;
      winner = controller.control.merged(winner);
      if (encodeJsonString(winner.toJson()) != encodeJsonString(controller.control.toJson())) controller.apply(winner, remote: true);
      if (incompleteControl) {
        status = L10n.text('Downloading analysis history…');
        return;
      }
      final storedDevice = controller.comics.metadata('device');
      final device = storedDevice is String && storedDevice.isNotEmpty ? storedDevice : uuidString();
      final controlData = encodeJson(controller.control.toJson());
      final controlName = 'taste-control-$device.json';
      if (controller.comics.metadata('control-upload-$account') != tasteDigest(controlData)) {
        await folder.write(controlName, controlData, existing: inventory.controls.where((file) => file.name == controlName).firstOrNull);
        controller.comics.setMetadata(tasteDigest(controlData), 'control-upload-$account');
      }
      if (!current()) return;
      final epoch = controller.control.epoch;
      // A reset revokes every old data chunk, even if an offline device later uploads one.
      for (final folderOfEpoch in inventory.epochs) {
        if (folderOfEpoch.name == epoch) continue;
        if (!current()) return;
        await folder.remove(folderOfEpoch);
      }
      if (!controller.control.cloudEnabled) {
        status = L10n.text('Analysis sync is off');
        return;
      }

      // Feed showings and today's picks: read every other device's file, then write this one's.
      final feedName = TasteFeedFile.fileName(device);
      final remote = <String, TasteFeedFile>{};
      for (final file in inventory.feeds) {
        if (file.name == feedName || file.size > maximumBytes) continue;
        try {
          final value = TasteFeedFile.fromJson(jsonObject(decodeJsonValue(await folder.read(file))));
          if (value.version != 1 || value.epoch != epoch || value.device == device || value.device.isEmpty) continue;
          remote[value.device] = value;
        } on Object {
          // Another device's showings are a hint; the next pass reads them again.
        }
      }
      if (!current() || controller.control.epoch != epoch) return;
      if (!mapEquals(remote, controller.remoteFeeds())) controller.setRemoteFeeds(remote);
      if (controller.control.enabled) {
        final feedData = encodeJson(controller.feedFile(device: device).toJson());
        if (controller.comics.metadata('feed-upload-$account') != tasteDigest(feedData)) {
          await folder.write(feedName, feedData, existing: inventory.feeds.where((file) => file.name == feedName).firstOrNull);
          controller.comics.setMetadata(tasteDigest(feedData), 'feed-upload-$account');
        }
      }

      final data = [
        for (final folderOfEpoch in inventory.epochs)
          if (folderOfEpoch.name == epoch) ...await folder.chunks(folderOfEpoch),
      ]..sort((a, b) => b.name.compareTo(a.name));
      if (!current()) return;
      var failures = 0, processed = 0;
      for (final file in data) {
        if (_seen.contains(file.name)) continue;
        if (processed >= chunksPerPass) break;
        try {
          if (file.size > maximumBytes) throw const FormatException();
          final chunk = TasteSyncChunk.fromJson(jsonObject(decodeJsonValue(await folder.read(file))));
          if (chunk.version != 1 || chunk.epoch != epoch || chunk.events.length > chunkEvents) {
            failures += 1;
            continue;
          }
          if (!current() || controller.control.epoch != epoch) return;
          final store = controller.store(chunk.mode);
          store.merge(chunk.events);
          for (final report in chunk.reports) {
            if (report.epoch == epoch) store.saveReport(report, uploaded: true);
          }
          _seen.add(file.name);
          processed += 1;
        } on Object {
          failures += 1;
        }
      }

      if (controller.control.enabled) {
        for (final store in stores) {
          final pending = store.pending(limit: chunkEvents);
          final firstMonth = pending.isEmpty ? null : _month(pending.first);
          var events = [for (final event in pending) if (_month(event) == firstMonth) event];
          final reports = store.pendingReports();
          if (events.isEmpty && reports.isEmpty) continue;
          final generation = controller.control.generation;
          final chunk = TasteSyncChunk(mode: store.mode, epoch: epoch, events: events, reports: reports);
          var bytes = encodeJson(chunk.toJson());
          while (bytes.length > chunkBytes && events.length > 1) {
            events = events.sublist(0, events.length - 1);
            chunk.events = events;
            bytes = encodeJson(chunk.toJson());
          }
          if (bytes.length > maximumBytes) throw const FormatException();
          final monthKey = events.isEmpty ? 'reports' : _month(events.first);
          final name = 'taste-$monthKey-$device-${store.mode.name}-${tasteDigest(bytes)}.json';
          if (!current() || !controller.control.enabled || !controller.control.cloudEnabled || controller.control.generation != generation) return;
          await folder.add(epoch, name, bytes);
          if (controller.control.epoch != epoch || controller.control.generation != generation) return;
          store.acknowledge([for (final event in events) event.id]);
          store.acknowledgeReports([for (final report in reports) report.id]);
          _seen.add(name);
        }
      }
      controller.comics.setMetadata(_seen.toList()..sort(), 'seen-$account');
      final waiting = data.any((file) => !_seen.contains(file.name));
      status = L10n.text(
        failures > 0
            ? 'Some analysis files could not be read.'
            : waiting
            ? 'Downloading analysis history…'
            : 'Analysis synced',
      );
    } on Object {
      status = L10n.text('Unable to sync now. Your data is saved on this device.');
    } finally {
      syncing = false;
      notifyListeners();
    }
  }

  /// `yyyy-MM` of an event in UTC, as `ISO8601DateFormatter` writes it.
  static String _month(TasteEvent event) {
    final date = DateTime.fromMicrosecondsSinceEpoch((event.at * 1e6).round(), isUtc: true);
    return '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}';
  }

  static final _uuid = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

  /// `TasteControl.validCloudControl`: a control another device wrote that this one can adopt.
  static bool validCloudControl(TasteControl control) =>
      control.version == 1 && (control.epoch == 'initial' || _uuid.hasMatch(control.epoch)) && control.timeZone.isNotEmpty;
}
