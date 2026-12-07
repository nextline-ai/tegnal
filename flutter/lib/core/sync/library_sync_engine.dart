import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../support/preferences.dart';
import '../support/swift_json.dart';
import 'library_sync_adapter.dart';
import 'library_sync_record.dart';

enum LibrarySyncHoldKind {
  /// Another device removed saved items that this device still has.
  incoming,

  /// This device's own library lost saved items since the last pass.
  outgoing,
}

/// A large removal waiting for the person (docs/features/library-data-safety.md, rule 4).
@immutable
class LibrarySyncHold {
  const LibrarySyncHold.incoming(this.count) : kind = LibrarySyncHoldKind.incoming;
  const LibrarySyncHold.outgoing(this.count) : kind = LibrarySyncHoldKind.outgoing;

  final LibrarySyncHoldKind kind;

  /// How many saved items would be removed.
  final int count;

  @override
  bool operator ==(Object other) => other is LibrarySyncHold && other.kind == kind && other.count == count;

  @override
  int get hashCode => Object.hash(kind, count);

  @override
  String toString() => 'LibrarySyncHold.${kind.name}($count)';
}

/// The person's answer to a hold.
enum LibrarySyncAnswer {
  /// Incoming: remove them here too (a backup is made first).
  removeThem,

  /// Incoming: this device's copies are recorded as new, so they come back everywhere.
  keepMine,

  /// Outgoing: send the removals to the other devices.
  removeOnOtherDevices,

  /// Outgoing: put the removed rows back from the record.
  bringThemBack,
}

/// `LibrarySyncEngine`: one sync record for this device, whatever carries it (Google Drive here). Each pass
/// captures this device's edits once, merges the documents by row clocks, applies only what changed and leaves
/// the document to post. See docs/features/library-data-safety.md.
class LibrarySyncEngine {
  LibrarySyncEngine({required this.directory, required this.device, required this.defaults, this.legacyLedger});

  static const ledgerName = 'library-ledger.json';

  /// Fewer removals than this never wait for the person.
  static const largeRemoval = 10;

  /// Set by a restore or Start Fresh with sync on (`UpdateBackup.libraryReplacedKey`).
  static const replacedKey = 'backup.libraryReplacedAt';

  /// Holds the record; device backups leave it out.
  final Directory directory;
  final String device;
  final Preferences defaults;

  /// The record Drive kept for the current account before the record was one per device; adopted once.
  File? Function()? legacyLedger;

  final cache = LibrarySyncSnapshotCache();
  LibrarySyncLedger? _ledger;
  LibrarySyncHold? _hold;
  LibrarySyncAnswer? _answer;

  /// Bumped whenever the record's changes change; each account is posted every revision once.
  int revision = 0;

  /// Tests: runs after the record was saved ahead of an apply, before the apply.
  @visibleForTesting
  void Function()? beforeApply;

  /// Set while a large removal waits for the person; nothing is applied or sent until it is answered.
  LibrarySyncHold? get hold => _hold;

  File get ledgerFile => File('${directory.path}/$ledgerName');

  /// What this device posts: its whole record of changes.
  Map<String, LibrarySyncChange> get changes => _ledger?.changes ?? const {};

  /// A restore or import changed both databases: read them afresh.
  void libraryRestored() => cache.invalidate();

  /// Records the answer for the next pass.
  void accept(LibrarySyncAnswer answer) {
    _answer = answer;
    _hold = null;
  }

  /// Sync went off: nothing waits any more.
  void dismissHold() {
    _hold = null;
    _answer = null;
  }

  /// The record on disk was reset: the next pass reads it afresh and joins.
  void forget() {
    _ledger = null;
    cache.invalidate();
    dismissHold();
  }

  /// One merge of the documents the carrier holds. Returns false when it stopped for the person ([hold]);
  /// nothing was applied or recorded then.
  Future<bool> pass(LibrarySyncAdapter adapter, List<LibrarySyncDocument> documents, {void Function()? repair, void Function()? applied}) async {
    var ledger = _load();
    // A pass that stopped while putting rows in place finishes that first, before anything is captured (rule 5).
    if (ledger.applying case final keys?) {
      final pending = keys.toSet();
      adapter.apply({
        for (final MapEntry(:key, :value) in ledger.changes.entries)
          if (pending.contains(key)) key: value,
      });
      cache.invalidate();
      ledger = ledger.copy()
        ..baseline = cache.snapshot(adapter)
        ..applying = null;
      await _save(ledger);
      _ledger = ledger;
    }
    var snapshot = cache.snapshot(adapter);
    if (_answer == LibrarySyncAnswer.bringThemBack) {
      adapter.apply({
        for (final MapEntry(:key, value: row) in ledger.baseline.entries)
          if (!snapshot.containsKey(key)) key: LibrarySyncChange(row: row, timestamp: 0, device: device, deleted: false),
      });
      cache.invalidate();
      snapshot = cache.snapshot(adapter);
      _answer = null;
    }

    final before = ledger.changes;
    final next = ledger.copy();
    final replacedAt = (defaults.object(replacedKey) as num?)?.toDouble();
    if (replacedAt != null) {
      // A restore or Start Fresh here: the restored library goes out as the newest state (rule 3).
      next.captureReplacement(snapshot, device: device, at: replacedAt);
    } else {
      // With nothing recorded yet, what this device holds is of unknown age: it fills in what the others lack
      // and loses to every edit and removal recorded elsewhere (rule 2).
      next.capture(snapshot, device: device, now: ledger.isEmpty ? 0 : null);
    }
    if (replacedAt == null && _answer != LibrarySyncAnswer.removeOnOtherDevices) {
      final removed = savedRemovals(next.changes, before).length;
      if (isLarge(removed, savedCount(ledger.baseline), share: 2)) {
        _hold = LibrarySyncHold.outgoing(removed);
        return false;
      }
    }

    final captured = Map.of(next.changes);
    for (final document in documents) {
      next.merge(document.changes);
    }
    var winners = {
      for (final key in next.changes.keys)
        if (next.changes[key] != captured[key]) key,
    };
    for (final key in winners) {
      next.changes[key] = LibrarySyncAdapter.mediaFreeOrUnchanged(next.changes[key]!);
    }
    winners = {
      for (final key in winners)
        if (next.changes[key] != captured[key]) key,
    };

    final removals = winners.where((key) {
      final change = next.changes[key]!;
      return change.deleted && snapshot.containsKey(key) && savedTables.contains(change.row.table);
    }).length;
    if (_answer == LibrarySyncAnswer.keepMine) {
      // Every removal from elsewhere that this device can answer with its own copy is recorded anew.
      final now = unixSeconds();
      for (final key in winners.toList()) {
        final removal = next.changes[key], row = snapshot[key];
        if (removal == null || !removal.deleted || row == null) continue;
        next.changes[key] = LibrarySyncChange(row: row, timestamp: math.max(now, removal.timestamp + 0.000001), device: device, deleted: false);
        winners.remove(key);
      }
    } else if (_answer != LibrarySyncAnswer.removeThem && isLarge(removals, savedCount(snapshot), share: 4)) {
      _hold = LibrarySyncHold.incoming(removals);
      return false;
    }

    if (winners.isNotEmpty) {
      // Rows received before but never put in place (a server added since, say) are tried again too.
      final applying = {...winners};
      for (final MapEntry(:key, value: change) in next.changes.entries) {
        if (!change.deleted && !snapshot.containsKey(key) && !ledger.baseline.containsKey(key)) applying.add(key);
      }
      next.applying = applying.toList()..sort();
      await _save(next);
      try {
        beforeApply?.call();
        adapter.apply({for (final key in applying) key: next.changes[key]!});
      } on Object {
        // The saved record still marks these rows; the next pass reads it and finishes them.
        _ledger = null;
        cache.invalidate();
        rethrow;
      }
      next.baseline = cache.snapshot(adapter);
      // Repairs (older documents' shared folders, say) go out as new edits.
      repair?.call();
      next.capture(cache.snapshot(adapter), device: device);
      next.applying = null;
      applied?.call();
    }
    final changesChanged = !changesEquality.equals(before, next.changes);
    if (changesChanged) revision += 1;
    final changed = changesChanged || !rowsEquality.equals(ledger.baseline, next.baseline) || ledger.applying != null || !ledgerFile.existsSync();
    _ledger = next;
    if (changed) await _save(next);
    if (replacedAt != null) defaults.remove(replacedKey);
    if (const {LibrarySyncAnswer.removeThem, LibrarySyncAnswer.removeOnOtherDevices, LibrarySyncAnswer.keepMine}.contains(_answer)) _answer = null;
    _hold = null;
    return true;
  }

  // MARK: Record

  /// This device's record; the first time, the record Drive kept for the current account before the record was
  /// one per device, else an empty record that joins (rule 2). The old per-account records go then.
  LibrarySyncLedger _load() {
    final cached = _ledger;
    if (cached != null) return cached;
    var loaded = LibrarySyncLedger();
    final file = ledgerFile;
    if (file.existsSync()) {
      loaded = _decode(file);
    } else {
      final legacy = legacyLedger?.call();
      if (legacy != null && legacy.existsSync()) loaded = _decode(legacy);
      removeLegacyLedgers(directory);
    }
    return _ledger = loaded;
  }

  static LibrarySyncLedger _decode(File file) {
    final ledger = LibrarySyncLedger.fromJson(decodeJsonValue(file.readAsBytesSync()));
    if (ledger.version != 1) throw const LibrarySyncError();
    return ledger;
  }

  Future<void> _save(LibrarySyncLedger ledger) async {
    final file = ledgerFile;
    await file.parent.create(recursive: true);
    final staging = File('${file.path}.tmp');
    await staging.writeAsBytes(encodeJson(ledger.toJson(), escapingSlashes: false), flush: true);
    await staging.rename(file.path);
  }

  /// The records Drive sync kept per Google account before the record was one per device.
  static void removeLegacyLedgers(Directory directory) {
    try {
      if (!directory.existsSync()) return;
      for (final entity in directory.listSync()) {
        final name = entity.uri.pathSegments.last;
        if (entity is File && name.startsWith('drive-sync-') && (name.endsWith('.json') || name.endsWith('.json.tmp'))) entity.deleteSync();
      }
    } on FileSystemException catch (error) {
      debugPrint('Old library sync records not removed: $error');
    }
  }

  /// Restore or Start Fresh with sync off, or Drive erased: the next time sync is on, this device joins (rule 3).
  /// This installation's ID beside it stays.
  static void resetRecord(Directory directory) {
    for (final name in [ledgerName, '$ledgerName.tmp']) {
      try {
        final file = File('${directory.path}/$name');
        if (file.existsSync()) file.deleteSync();
      } on FileSystemException catch (error) {
        debugPrint('Library sync record not removed: $error');
      }
    }
    removeLegacyLedgers(directory);
  }

  // MARK: Large removals

  /// What a person counts as saved: comics works, saved images and saved videos.
  static const savedTables = {'manga.works', 'booru.favorites', 'booru.video_saved'};

  static int savedCount(Map<String, LibrarySyncRow> rows) => rows.values.where((row) => savedTables.contains(row.table)).length;

  /// Saved items this capture removed that the record held as present.
  static List<String> savedRemovals(Map<String, LibrarySyncChange> changes, Map<String, LibrarySyncChange> before) => [
    for (final MapEntry(:key, value: change) in changes.entries)
      if (change.deleted && savedTables.contains(change.row.table) && before[key]?.deleted != true) key,
  ];

  /// At least [largeRemoval] items and at least 1/[share] of [total].
  static bool isLarge(int removed, int total, {required int share}) => removed >= largeRemoval && removed * share >= total;
}
