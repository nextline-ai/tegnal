import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../domain/models.dart';
import '../storage/app_database.dart';
import '../storage/folder_rules.dart';
import '../support/l10n.dart';
import '../support/preferences.dart';
import 'combined_catalog.dart';
import 'content_environment.dart';
import 'content_errors.dart';
import 'gallery_content.dart';
import 'keyed_work_extras.dart';
import 'manga_urls.dart';
import 'site_account.dart';

/// `FavoritePlace`: where a saved work sits for a website's favorites: a category's (or list's)
/// folder, or anywhere else.
class FavoritePlace {
  const FavoritePlace.category(int this.category);
  const FavoritePlace._unassigned() : category = null;
  static const unassigned = FavoritePlace._unassigned();

  final int? category;

  /// A work in a category's folder is not also "anywhere else".
  static Set<FavoritePlace> normalized(Set<FavoritePlace> places) => places.any((place) => place.category != null) ? places.difference({unassigned}) : places;

  @override
  bool operator ==(Object other) => other is FavoritePlace && other.category == category;
  @override
  int get hashCode => category.hashCode;
  @override
  String toString() => category == null ? 'unassigned' : 'category($category)';
}

/// What `SiteFavoriteFolders` keeps for one website.
class SiteFavoriteState {
  SiteFavoriteState({
    Map<int, String>? folders,
    this.unassigned,
    this.baseline,
    Set<int>? localOnly,
    this.lastPull,
    this.exclusive,
    Set<int>? ignored,
    this.setUpAt,
    this.pendingRemovals,
    this.approvedRemovals,
  })
    : folders = folders ?? {},
      localOnly = localOnly ?? {},
      ignored = ignored ?? {};

  /// Favorites category or list → the sync identity of its folder.
  final Map<int, String> folders;

  /// Where works in other folders are kept on the website: a category the account left empty, or
  /// one chosen in settings. Null keeps them in the app only.
  int? unassigned;

  /// The categories holding each work after the last sync; null before the first.
  Map<int, Set<int>>? baseline;

  /// Works never sent to the website: saved before the sync began, or ones it cannot keep.
  final Set<int> localOnly;
  DateTime? lastPull;

  /// Whether a favorite sits in one category at a time; null reads as true.
  bool? exclusive;

  /// Favorites left as they are on both sides: the ones already on the website when the person chose
  /// to keep the library as it was, and works deleted in the app only. Put in a category's folder by
  /// hand, a work is synced after all.
  final Set<int> ignored;

  /// When the sync was set up, so works brought in then can be told apart later.
  DateTime? setUpAt;

  /// Removals too many to make without asking: nothing changes on either side until the person answers.
  FavoriteRemovals? pendingRemovals;

  /// Removals the person agreed to, made as the syncs that carry them out reach them.
  FavoriteRemovals? approvedRemovals;

  Map<String, Object?> toJson() => {
    'folders': {for (final MapEntry(:key, :value) in folders.entries) '$key': value},
    'unassigned': ?unassigned,
    if (baseline case final baseline?) 'baseline': {for (final MapEntry(:key, :value) in baseline.entries) '$key': value.toList()..sort()},
    'localOnly': localOnly.toList()..sort(),
    if (lastPull case final lastPull?) 'lastPull': lastPull.millisecondsSinceEpoch / 1000,
    'exclusive': ?exclusive,
    if (ignored.isNotEmpty) 'ignored': ignored.toList()..sort(),
    if (setUpAt case final setUpAt?) 'setUpAt': setUpAt.millisecondsSinceEpoch / 1000,
    if (pendingRemovals case final pending?) 'pendingRemovals': pending.toJson(),
    if (approvedRemovals case final approved?) 'approvedRemovals': approved.toJson(),
  };

  static SiteFavoriteState? fromJson(Object? json) {
    if (json is! Map) return null;
    Set<int> ints(Object? list) => list is List ? list.whereType<num>().map((value) => value.toInt()).toSet() : {};
    final folders = <int, String>{};
    if (json['folders'] case final Map map) {
      for (final MapEntry(:key, :value) in map.entries) {
        final category = int.tryParse('$key');
        if (category != null && value is String) folders[category] = value;
      }
    }
    Map<int, Set<int>>? baseline;
    if (json['baseline'] case final Map map) {
      baseline = {for (final MapEntry(:key, :value) in map.entries) ?int.tryParse('$key'): ints(value)};
    }
    final pulled = json['lastPull'];
    final setUp = json['setUpAt'];
    return SiteFavoriteState(
      folders: folders,
      unassigned: (json['unassigned'] as num?)?.toInt(),
      baseline: baseline,
      localOnly: ints(json['localOnly']),
      lastPull: pulled is num ? DateTime.fromMillisecondsSinceEpoch((pulled * 1000).round()) : null,
      exclusive: json['exclusive'] as bool?,
      ignored: ints(json['ignored']),
      setUpAt: setUp is num ? DateTime.fromMillisecondsSinceEpoch((setUp * 1000).round()) : null,
      pendingRemovals: FavoriteRemovals.fromJson(json['pendingRemovals']),
      approvedRemovals: FavoriteRemovals.fromJson(json['approvedRemovals']),
    );
  }
}

/// `SiteFavoriteFolders`: each signed-in website's favorites categories and the app folders kept in
/// step with them. Kept as JSON text, since stored preferences hold only plain values.
class SiteFavoriteFolders {
  /// Image servers keep their own states under other keys, by server.
  SiteFavoriteFolders(this._preferences, {String statesKey = SiteFavoriteKeys.mangaStates, String declinedKey = SiteFavoriteKeys.mangaDeclined})
    // ignore: prefer_initializing_formals
    : _statesKey = statesKey,
      // ignore: prefer_initializing_formals
      _declinedKey = declinedKey;

  static SiteFavoriteFolders get shared => SiteFavoriteFolders(ContentPreferences.defaults);

  final Preferences _preferences;
  final String _statesKey;
  final String _declinedKey;

  /// The name another device knows a site by in the synced record of works left alone. Comics
  /// websites go by their address everywhere; an image server's id is this device's own, so the
  /// image sync names it by its address. Null keeps a site's choices on this device.
  String? Function(String site) syncedName = _sameName;
  static String? _sameName(String site) => site;

  Map<String, Object?> get _states {
    final text = _preferences.string(_statesKey);
    if (text == null) return {};
    try {
      final value = jsonDecode(text);
      return value is Map<String, Object?> ? value : {};
    } on FormatException {
      return {};
    }
  }

  Set<String> get _declined {
    final stored = _preferences.object(_declinedKey);
    return stored is List ? stored.whereType<String>().toSet() : {};
  }

  /// A website whose favorites are synced, with what was learned about them.
  SiteFavoriteState? state(String site) => SiteFavoriteState.fromJson(_states[site]);

  void setState(SiteFavoriteState state, String site, {DateTime? now}) {
    final states = _states;
    final before = SiteFavoriteState.fromJson(states[site]);
    _recordKept(before?.ignored ?? const {}, state.ignored, site, now ?? DateTime.now());
    _preferences.set(_statesKey, jsonEncode({...states, site: state.toJson()}));
    _preferences.set(_declinedKey, (_declined..remove(site)).toList()..sort());
    _answered(site);
  }

  List<String> get syncedSites => _states.keys.toList()..sort();

  /// Stops syncing a website. Turned off by hand, it is not set up again on its own.
  void remove(String site, {required bool declined}) {
    _preferences.set(_statesKey, jsonEncode({..._states}..remove(site)));
    if (declined) {
      _preferences.set(_declinedKey, (_declined..add(site)).toList()..sort());
      _answered(site);
    }
  }

  bool isDeclined(String site) => _declined.contains(site);

  String get _askKey => SiteFavoriteKeys(_statesKey, _declinedKey).asksAgain;

  Set<String> get _asking {
    final stored = _preferences.object(_askKey);
    return stored is List ? stored.whereType<String>().toSet() : {};
  }

  /// Whether a restore asked this account to be asked again, so it is not set up on its own even when it has no
  /// favorites. Lasts until the account's state is set or it is declined.
  bool asksAgain(String site) => _asking.contains(site);

  void _answered(String site) {
    final asking = _asking;
    if (!asking.remove(site)) return;
    _preferences.set(_askKey, asking.isEmpty ? null : (asking.toList()..sort()));
  }

  // Works left alone, on every device.
  //
  // The works left alone on a website are a set every device adds to and takes from, while device
  // sync carries a preference as one value, the newest write winning. So the synced value keeps
  // each work with the time of its last change rather than a bare set: a positive time means left
  // alone since then, a negative one no longer left alone since then (the work was put in a
  // category's folder by hand, went from the website, or a cleanup was undone). Each device takes
  // what the record says over what it holds, and adds what it holds that the record lacks, as
  // when another device's write replaced its own. Taking a work out therefore stays taken out
  // everywhere instead of coming back from another device's copy, which a plain union would do.
  // Entries taken out are forgotten after a year.
  static const _keptMemory = 365 * 24 * 3600.0;

  String get _keptKey => SiteFavoriteKeys(_statesKey, _declinedKey).kept;

  /// The synced record: site name → work number → time in seconds (negative: no longer left alone).
  Map<String, Map<String, double>> get _keptRecord {
    var stored = _preferences.object(_keptKey);
    if (stored is String) {
      try {
        stored = jsonDecode(stored);
      } on FormatException {
        return {};
      }
    }
    if (stored is! Map) return {};
    return {
      for (final MapEntry(:key, :value) in stored.entries)
        if (key is String && value is Map)
          key: {
            for (final MapEntry(key: id, value: time) in value.entries)
              if (id is String && time is num) id: time.toDouble(),
          },
    };
  }

  void _saveKept(Map<String, Map<String, double>> record) => _preferences.set(_keptKey, <String, Object>{...record});

  /// Notes what changed in a site's left-alone works in the synced record. A change the record
  /// already shows keeps its time, so merging another device's choices never stamps them anew.
  void _recordKept(Set<int> before, Set<int> after, String site, DateTime now) {
    if (setEquals(before, after)) return;
    final name = syncedName(site);
    if (name == null) return;
    final record = _keptRecord;
    final old = record[name] ?? const <String, double>{};
    final entries = {...old};
    final time = now.millisecondsSinceEpoch / 1000;
    for (final id in after.difference(before)) {
      if ((entries['$id'] ?? -1) <= 0) entries['$id'] = time;
    }
    for (final id in before.difference(after)) {
      if ((entries['$id'] ?? 1) > 0) entries['$id'] = -time;
    }
    entries.removeWhere((_, value) => !(value > 0 || -value > time - _keptMemory));
    if (mapEquals(entries, record[name])) return;
    if (entries.isEmpty) {
      record.remove(name);
    } else {
      record[name] = entries;
    }
    _saveKept(record);
  }

  /// Brings what other devices chose into [state]'s works left alone, and what this device holds
  /// that the record lacks into the record. Saving the state afterwards keeps the record as is.
  void mergeKept(SiteFavoriteState state, String site, {DateTime? now}) {
    final name = syncedName(site);
    if (name == null) return;
    final record = _keptRecord;
    final entries = {...?record[name]};
    final ignored = {...state.ignored};
    for (final MapEntry(key: key, value: time) in entries.entries) {
      final id = int.tryParse(key);
      if (id == null) continue;
      if (time > 0) {
        ignored.add(id);
      } else {
        ignored.remove(id);
      }
    }
    final missing = ignored.where((id) => !entries.containsKey('$id')).toList();
    if (missing.isNotEmpty) {
      final time = (now ?? DateTime.now()).millisecondsSinceEpoch / 1000;
      for (final id in missing) {
        entries['$id'] = time;
      }
      record[name] = entries;
      _saveKept(record);
    }
    if (!setEquals(ignored, state.ignored)) {
      state.ignored
        ..clear()
        ..addAll(ignored);
    }
  }
}

/// Where the favorites sync keeps its states in a preferences store. [states] and [declined] are the
/// full stored key names, so the same shape serves the plain keys and the image mode's prefixed ones.
class SiteFavoriteKeys {
  const SiteFavoriteKeys(this.states, this.declined);
  static const mangaStates = 'manga.favoriteSync', mangaDeclined = 'manga.favoriteSyncDeclined';
  static const booruStates = 'booru.favoriteSync', booruDeclined = 'booru.favoriteSyncDeclined';
  static const manga = SiteFavoriteKeys(mangaStates, mangaDeclined);
  static const booru = SiteFavoriteKeys(booruStates, booruDeclined);

  final String states;
  final String declined;

  /// Set by a restore: the accounts that existed then, which are asked how to start even with no favorites.
  String get asksAgain => '${states}AskAgain';

  /// The works left alone on each website ("Delete in App Only", "Keep My Library As It Is"), as
  /// device sync carries them to the person's other devices (`LibrarySyncAdapter`).
  String get kept => '${states}Kept';
  static const mangaKept = '${mangaStates}Kept', booruKept = '${booruStates}Kept';

  /// After a restore the restored library would otherwise be compared with today's favorites and the
  /// changes it undid made again, so every sync waits for the first-sync choice once more. Accounts
  /// declined in the backup or on the device stay declined.
  static Map<String, Object> restoredPreferences(Map<String, Object> restored, {required Map<String, Object> current, required SiteFavoriteKeys keys}) {
    List<String> names(Object? value) => value is List ? value.whereType<String>().toList() : const [];
    final values = {...restored};
    final declined = {...names(restored[keys.declined]), ...names(current[keys.declined])};
    values.remove(keys.states);
    if (declined.isEmpty) {
      values.remove(keys.declined);
    } else {
      values[keys.declined] = declined.toList()..sort();
    }
    // The accounts the restore leaves unanswered: every one that had a state, in the backup or on the device,
    // or was still waiting from an earlier restore.
    Iterable<String> accounts(Object? text) {
      try {
        final states = text is String ? jsonDecode(text) : null;
        return states is Map ? states.keys.cast<String>() : const [];
      } on Object {
        return const [];
      }
    }

    final asking = {
      ...accounts(restored[keys.states]),
      ...accounts(current[keys.states]),
      ...names(restored[keys.asksAgain]),
      ...names(current[keys.asksAgain]),
    }..removeAll(declined);
    if (asking.isEmpty) {
      values.remove(keys.asksAgain);
    } else {
      values[keys.asksAgain] = asking.toList()..sort();
    }
    return values;
  }
}

/// One request a sync sends: a work added to a category (moved there, where a favorite has one) or
/// taken out of it.
class FavoriteSiteChange {
  const FavoriteSiteChange(this.id, this.category, {required this.adds});
  final int id;
  final int category;
  final bool adds;

  @override
  bool operator ==(Object other) => other is FavoriteSiteChange && other.id == id && other.category == category && other.adds == adds;
  @override
  int get hashCode => Object.hash(id, category, adds);
  @override
  String toString() => '${adds ? 'add' : 'remove'}($id, $category)';
}

/// `FavoriteSyncPlan`: what one sync changes on each side. Comparing each work's places with where
/// it was after the last sync tells which side added or took it away; the other side follows, and
/// when both changed the same place, the website wins.
class FavoriteSyncPlan {
  /// The places each saved work ends up in; an empty set removes it from the library.
  final local = <int, Set<FavoritePlace>>{};
  final site = <FavoriteSiteChange>[];

  /// The categories holding each work once the plan is carried out.
  final settled = <int, Set<int>>{};

  /// Works that stop being sent, and works that start being sent again.
  final keepLocal = <int>[];
  final stopKeepingLocal = <int>[];

  /// Ignored works that join the sync again: put in a category's folder, or gone from the website.
  final stopIgnoring = <int>[];

  bool get isEmpty => local.isEmpty && site.isEmpty;

  /// A copy whose parts can change without changing this plan.
  FavoriteSyncPlan copy() => FavoriteSyncPlan()
    ..local.addAll({for (final MapEntry(:key, :value) in local.entries) key: {...value}})
    ..site.addAll(site)
    ..settled.addAll({for (final MapEntry(:key, :value) in settled.entries) key: {...value}})
    ..keepLocal.addAll(keepLocal)
    ..stopKeepingLocal.addAll(stopKeepingLocal)
    ..stopIgnoring.addAll(stopIgnoring);

  /// Works the plan takes out of the library.
  Set<int> get removedHere => {
    for (final MapEntry(key: id, value: places) in local.entries)
      if (places.isEmpty) id,
  };

  /// [local] is where each saved work sits; [remote] the categories holding each favorite, or the
  /// baseline to send only changes made in the app. A category without a folder counts as
  /// anywhere else, and a work kept anywhere else stays in the categories without folders it is in.
  static FavoriteSyncPlan make({
    required Map<int, Set<FavoritePlace>> local,
    required Map<int, Set<int>> remote,
    required Map<int, Set<int>>? base,
    required Set<int> folders,
    required int? unassigned,
    required Set<int> localOnly,
    bool exclusive = true,
    Set<int> ignored = const {},
  }) {
    Set<FavoritePlace> places(Set<int> categories) =>
        FavoritePlace.normalized({for (final category in categories) folders.contains(category) ? FavoritePlace.category(category) : FavoritePlace.unassigned});
    final plan = FavoriteSyncPlan();
    final ids = {...local.keys, ...remote.keys, ...?base?.keys}.toList()..sort();
    for (final id in ids) {
      final l = FavoritePlace.normalized(local[id] ?? const {});
      final rawRemote = remote[id] ?? const <int>{};
      final r = places(rawRemote);
      var b = base == null ? null : places(base[id] ?? const {});
      if (ignored.contains(id)) {
        if (rawRemote.isEmpty) {
          // Gone from the website, it stays where it is in the app and isn't sent back.
          plan.stopIgnoring.add(id);
          if (l.isNotEmpty) plan.keepLocal.add(id);
          continue;
        }
        if (!l.any((place) => place.category != null)) continue;
        // Put in a category folder by hand, it is synced after all.
        plan.stopIgnoring.add(id);
        b = {};
      }
      if (localOnly.contains(id)) {
        if (rawRemote.isNotEmpty) {
          plan.stopKeepingLocal.add(id);
        } else if (l.any((place) => place.category != null)) {
          // Put in a category folder by hand, it is sent after all.
          plan.stopKeepingLocal.add(id);
          b = {};
        } else {
          continue;
        }
      }
      final Set<FavoritePlace> result;
      if (b case final b?) {
        result = FavoritePlace.normalized({
          for (final place in {...l, ...r, ...b})
            if (l.contains(place) == r.contains(place)
                ? l.contains(place)
                // Changed on the website, or on both sides: the website wins.
                : r.contains(place) != b.contains(place)
                ? r.contains(place)
                : l.contains(place))
              place,
        });
      } else {
        // The library saved before the sync began is not sent all at once.
        if (rawRemote.isEmpty && setEquals(l, {FavoritePlace.unassigned})) {
          plan.keepLocal.add(id);
          continue;
        }
        result = FavoritePlace.normalized({...l, ...r});
      }
      if (!setEquals(result, l) && (result.isNotEmpty || l.isNotEmpty)) plan.local[id] = result;
      // The categories the website should hold the work in.
      var wanted = {for (final place in result) ?place.category};
      if (setEquals(result, {FavoritePlace.unassigned})) {
        // Without a category kept for other folders the work stays in the app, rather than being
        // mixed into a category the account uses for something else.
        final elsewhere = rawRemote.difference(folders);
        if (elsewhere.isNotEmpty) {
          wanted = elsewhere;
        } else if (unassigned != null) {
          wanted = {unassigned};
        }
      } else if (!exclusive && result.isNotEmpty) {
        // Lists without folders keep what they hold; only a work taken away leaves them too.
        wanted.addAll(rawRemote.difference(folders));
      }
      if (exclusive && wanted.length > 1) {
        // The website keeps one: where it already is, else the folder it was just put in.
        final added = wanted.where((category) => !(b ?? const {}).contains(FavoritePlace.category(category))).toList()..sort();
        final chosen = rawRemote.where(wanted.contains).firstOrNull ?? added.firstOrNull ?? (wanted.toList()..sort()).first;
        wanted = {chosen};
      }
      if (setEquals(wanted, rawRemote)) {
        if (wanted.isNotEmpty) plan.settled[id] = wanted;
        continue;
      }
      if (exclusive) {
        if (wanted.isNotEmpty) {
          plan.site.add(FavoriteSiteChange(id, wanted.first, adds: true));
        } else {
          plan.site.add(FavoriteSiteChange(id, (rawRemote.toList()..sort()).first, adds: false));
        }
      } else {
        for (final category in wanted.difference(rawRemote).toList()..sort()) {
          plan.site.add(FavoriteSiteChange(id, category, adds: true));
        }
        for (final category in rawRemote.difference(wanted).toList()..sort()) {
          plan.site.add(FavoriteSiteChange(id, category, adds: false));
        }
      }
      if (wanted.isNotEmpty) plan.settled[id] = wanted;
    }
    return plan;
  }
}

/// `settled[id] = value`, where a missing value removes the entry.
void _setOrRemove(Map<int, Set<int>> map, int id, Set<int>? value) {
  if (value == null) {
    map.remove(id);
  } else {
    map[id] = value;
  }
}

/// `FavoriteRemovals`: favorites one sync would remove: works leaving the library because the
/// website no longer has them, and favorites leaving the website because the library no longer has them.
class FavoriteRemovals {
  FavoriteRemovals({Set<int>? local, Set<int>? site, this.alerted = false}) : local = local ?? {}, site = site ?? {};

  /// Gone from the website; the sync would take them out of the library.
  Set<int> local;

  /// Gone from the library; the sync would take them off the website.
  Set<int> site;

  /// Whether the person was alerted to this question already; it is shown once.
  bool alerted;

  bool get isEmpty => local.isEmpty && site.isEmpty;

  FavoriteRemovals copy() => FavoriteRemovals(local: {...local}, site: {...site}, alerted: alerted);

  Map<String, Object?> toJson() => {'local': local.toList()..sort(), 'site': site.toList()..sort(), 'alerted': alerted};

  static FavoriteRemovals? fromJson(Object? json) {
    if (json is! Map) return null;
    Set<int> ints(Object? list) => list is List ? list.whereType<num>().map((value) => value.toInt()).toSet() : {};
    return FavoriteRemovals(local: ints(json['local']), site: ints(json['site']), alerted: json['alerted'] == true);
  }

  @override
  bool operator ==(Object other) => other is FavoriteRemovals && setEquals(other.local, local) && setEquals(other.site, site) && other.alerted == alerted;
  @override
  int get hashCode => Object.hash(Object.hashAllUnordered(local), Object.hashAllUnordered(site), alerted);
  @override
  String toString() => 'FavoriteRemovals(local: $local, site: $site, alerted: $alerted)';
}

/// `FavoriteSyncSafety`: the checks every favorites sync passes before it changes anything: a read
/// that came back short never stands for removals, and removals too many to be ordinary wait for the person.
abstract final class FavoriteSyncSafety {
  /// A read with no favorites at all is believed only while the last sync knew fewer than this many.
  static const emptyReadMinimum = 5;

  /// One sync asks first before removing at least this many favorites on one side...
  static const askingMinimum = 10;

  /// ...that are also at least this share of the website's synced favorites.
  static const askingShare = 0.25;

  /// Whether a read can't tell which favorites went from the website: it stopped short, or it
  /// found nothing where the last sync found several.
  static bool isShort(AccountFavorites read, Map<int, Set<int>>? baseline) =>
      !read.complete || (read.members.isEmpty && (baseline?.length ?? 0) >= emptyReadMinimum);

  /// The website's favorites as a short read leaves them: what was read, and everything else as
  /// the last sync left it. Lists that hold a work together keep the ones the read missed; a
  /// favorite in one category at a time is where the read found it.
  static Map<int, Set<int>> filled(Map<int, Set<int>> read, Map<int, Set<int>>? baseline, {required bool exclusive}) {
    final result = {for (final MapEntry(:key, :value) in (baseline ?? const <int, Set<int>>{}).entries) key: {...value}};
    for (final MapEntry(key: id, value: categories) in read.entries) {
      result[id] = exclusive ? {...categories} : {...categories, ...?result[id]};
    }
    return result;
  }

  /// The plan without a single removal on either side, for a short read: the works stay where they
  /// are, and the last sync's record of them stays too, so a full read later decides.
  static FavoriteSyncPlan withoutRemovals(FavoriteSyncPlan plan, {required Map<int, Set<int>> remote, required Map<int, Set<int>>? base}) {
    final result = plan.copy();
    final removedHere = plan.removedHere;
    result.local.removeWhere((_, places) => places.isEmpty);
    for (final id in removedHere) {
      _setOrRemove(result.settled, id, base?[id]);
    }
    // A work that would leave any category or list on the website keeps every request for now.
    final leaving = {
      for (final change in plan.site)
        if (!change.adds) change.id,
    };
    result.site.removeWhere((change) => leaving.contains(change.id));
    for (final id in leaving) {
      _setOrRemove(result.settled, id, remote[id]);
    }
    return result;
  }

  /// What a plan removes on each side: works it takes out of the library, and favorites it takes
  /// off the website altogether (a move between lists is not one).
  static FavoriteRemovals removals(FavoriteSyncPlan plan) => FavoriteRemovals(
    local: plan.removedHere,
    site: {
      for (final change in plan.site)
        if (!change.adds && plan.settled[change.id] == null) change.id,
    },
  );

  /// Whether removing [count] of the [synced] favorites in one sync needs the person's answer.
  static bool needsAsking(int count, int synced) => count >= askingMinimum && count >= synced * askingShare;

  /// The question a plan raises, or null when it may go ahead: removals the person already agreed
  /// to don't count again. Each side is weighed on its own.
  static FavoriteRemovals? question(FavoriteSyncPlan plan, {required int synced, required FavoriteRemovals? approved}) {
    final found = removals(plan);
    final local = found.local.difference(approved?.local ?? const {}), site = found.site.difference(approved?.site ?? const {});
    if (!needsAsking(local.length, synced) && !needsAsking(site.length, synced)) return null;
    return found;
  }

  /// What is left of an approval once a sync has run: removals still to be made. A sync that read
  /// the website in full made every removal from the library it was going to; favorites the
  /// website still holds wait for a later sync, as only so many requests go in one.
  static FavoriteRemovals? remaining(FavoriteRemovals? approved, {required FavoriteSyncPlan plan, required Map<int, Set<int>> settled, required bool readInFull}) {
    if (approved == null) return null;
    final result = approved.copy();
    if (readInFull) result.local = {};
    final unsent = {
      for (final change in plan.site)
        if (!change.adds && settled[change.id] != null) change.id,
    };
    result.site = result.site.intersection(unsent);
    return result.isEmpty ? null : result;
  }

  /// The record kept while the website's requests are under way. A work with a request still to
  /// make is recorded as the website held it when read, so a sync cut short (the app closed, the
  /// connection lost) finds the library ahead of the record and sends the change again, instead
  /// of taking the website's older state for the newer one and undoing the library.
  static Map<int, Set<int>> beforeSending(Map<int, Set<int>> settled, {required FavoriteSyncPlan plan, required Map<int, Set<int>> remote}) {
    final result = {...settled};
    for (final id in {for (final change in plan.site) change.id}) {
      _setOrRemove(result, id, remote[id]);
    }
    return result;
  }

  /// Keeping everything: each work missing on one side is put back there. A work gone from the
  /// website goes back to it, and a favorite gone from the library comes back to the library,
  /// because the last sync forgets having seen either, so the next sync takes it for new.
  static Map<int, Set<int>>? keepingEverything(FavoriteRemovals question, Map<int, Set<int>>? baseline) {
    if (baseline == null) return null;
    final forgotten = {...question.local, ...question.site};
    return {
      for (final MapEntry(:key, :value) in baseline.entries)
        if (!forgotten.contains(key)) key: value,
    };
  }
}

/// `FavoriteRemovalQuestion`: a favorites sync holding back removals until the person answers, as
/// its alert and its settings show it.
class FavoriteRemovalQuestion {
  const FavoriteRemovalQuestion({required this.site, required this.name, required this.removals});

  /// The comics website's address, or the image server's id.
  final String site;

  /// The website as the person knows it.
  final String name;
  final FavoriteRemovals removals;

  static const title = 'Remove These Favorites?';
  static const removeChoice = 'Remove These Favorites';
  static const keepChoice = 'Keep All Favorites';

  String get message => [
    if (removals.local.isNotEmpty)
      L10n.text('%@ no longer has %@ of your synced favorites, so syncing would take them out of your library.', [name, '${removals.local.length}']),
    if (removals.site.isNotEmpty)
      L10n.text('%@ synced favorites are no longer in your library, so syncing would take them off %@.', ['${removals.site.length}', name]),
    L10n.text("Nothing has changed yet. Remove them, or keep all of them: what's missing on one side is put back from the other."),
  ].join(' ');
}

/// `SiteFavoritesSync`: keeps each signed-in website's favorites categories and their folders the
/// same while the app is open. The first time a website's favorites can be read, each category or
/// list that holds works becomes a folder of the same name (or the folder already named so).
class SiteFavoritesSync extends ChangeNotifier {
  SiteFavoritesSync({required this.database, required this.content, this.startCoverQueue, this.storeOverride, SiteContent Function(String site)? siteContent})
    : _siteContent = siteContent ?? SiteContent.of;

  final AppDatabase database;
  final ContentEnvironment content;
  final void Function()? startCoverQueue;

  /// Tests pass their own; the app reads the shared one.
  final SiteFavoriteFolders? storeOverride;
  final SiteContent Function(String site) _siteContent;
  final _syncing = <String>{};

  /// A sync asked for while one was running, run again once it ends (true when it reads the
  /// website), so a work saved during a sync is not left until the next change.
  final _syncAgain = <String, bool>{};

  /// When each website's favorites were last read because the person pulled to refresh.
  final _refreshedAt = <String, DateTime>{};
  StreamSubscription<int>? _changes;
  Timer? _settle;

  /// At most this many favorites are changed on a website in one sync; the rest wait for the next.
  static const sendsPerSync = 30;

  /// Set at launch, so settings and sign-in reach the one the app runs.
  static SiteFavoritesSync? shared;

  SiteFavoriteFolders get store => storeOverride ?? SiteFavoriteFolders.shared;

  /// A website's signed-in account that can keep favorites, by host; null without one.
  String? accountHost(String site) {
    final host = SiteScope.run(site, () => MangaUrls.configuredHost);
    if (host.isEmpty || !SiteAccount.isSignedInAt(host) || SiteAccount.refusesAccess(host)) return null;
    return host;
  }

  /// A website whose favorites can be synced, waiting for the person to choose how to start.
  SiteFavoritesSetupOffer? offer;

  /// The first time a website's favorites can be read, nothing changes yet: the person is shown what
  /// bringing them in would do and chooses ([answer]). Turned off by hand, only [requested] offers it again.
  Future<void> setUp(String site, {bool requested = false}) async {
    if (store.state(site) != null || (!requested && store.isDeclined(site)) || accountHost(site) == null) return;
    if (offer != null && offer!.site != site) return;
    // Read before anything is offered, so a website that keeps the account out asks nothing.
    final AccountFavorites favorites;
    try {
      favorites = await _siteContent(site).accountFavoriteLists();
    } on Object {
      return;
    }
    final made = setUpOffer(site, favorites);
    // A website with no favorites has nothing to bring in or leave alone, except after a restore,
    // when bringing in would send the restored folders to the website without asking.
    if (made.favoriteCount == 0 && !store.asksAgain(site)) return _start(made, SiteFavoritesSetupChoice.bringIn);
    if ((offer != null && offer!.site != site) || store.state(site) != null) return;
    offer = made;
    notifyListeners();
  }

  /// What bringing a website's favorites in would change, worked out without changing anything.
  SiteFavoritesSetupOffer setUpOffer(String site, AccountFavorites favorites) {
    final state = SiteFavoriteState(exclusive: favorites.exclusive);
    final matches = _categoryFolderMatches(favorites, state);
    final reused = <int, int>{for (final match in matches) match.category: ?match.folder?.id};
    final categories = {for (final match in matches) match.category};
    final plan = FavoriteSyncPlan.make(
      local: _savedPlaces(reused),
      remote: favorites.members,
      base: null,
      folders: categories,
      unassigned: favorites.spareCategory(besides: categories),
      localOnly: const {},
      exclusive: favorites.exclusive,
    );
    var newWorks = 0;
    var filedWorks = 0;
    for (final MapEntry(key: id, value: places) in plan.local.entries) {
      if (places.isEmpty) continue;
      if (database.getWork(id) == null) {
        newWorks += 1;
      } else {
        filedWorks += 1;
      }
    }
    final host = SiteScope.run(site, () => MangaUrls.configuredHost);
    return SiteFavoritesSetupOffer(
      site: site,
      host: host.isEmpty ? site : host,
      favorites: favorites,
      favoriteCount: favorites.members.length,
      newWorks: newWorks,
      filedWorks: filedWorks,
      newFolders: [for (final match in matches) if (match.folder == null) match.name],
    );
  }

  /// The person's answer to how a website's favorites start syncing; null asks again next time.
  Future<void> answer(SiteFavoritesSetupChoice? choice) async {
    final made = offer;
    if (made == null) return;
    offer = null;
    notifyListeners();
    if (choice == null) return;
    if (choice == SiteFavoritesSetupChoice.off) {
      stop(made.site);
    } else {
      await _start(made, choice);
    }
    // Another signed-in website waiting to be asked comes next.
    for (final site in ComicSites.all) {
      if (site == made.site || offer != null) continue;
      await setUp(site);
    }
  }

  /// Bringing in fills a folder for each category that holds works and adds the favorites the app
  /// lacks. Keeping the library leaves every favorite already on the website alone on both sides, so
  /// only what is added or removed from now on is synced.
  Future<void> _start(SiteFavoritesSetupOffer offer, SiteFavoritesSetupChoice choice) async {
    if (store.state(offer.site) != null || accountHost(offer.site) == null) return;
    final favorites = offer.favorites;
    final state = SiteFavoriteState(
      exclusive: favorites.exclusive,
      setUpAt: DateTime.now(),
      ignored: choice == SiteFavoritesSetupChoice.keepLibrary ? favorites.members.keys.toSet() : null,
    );
    _linkCategoryFolders(favorites, state);
    state.unassigned = favorites.spareCategory(besides: state.folders.keys.toSet());
    store.setState(state, offer.site);
    notifyListeners();
    // Searches the account keeps come in as saved searches; they are not synced back.
    if (choice == SiteFavoritesSetupChoice.bringIn && favorites.searches.isNotEmpty) {
      try {
        database.addSavedSearches(favorites.searches);
      } on Object {
        // A search that can't be saved leaves the favorites to sync all the same.
      }
    }
    await sync(offer.site, remote: favorites);
  }

  /// Each favorites category holding works the sync looks after, with the unlinked folder already
  /// named so, if there is one, apart from the category kept for other folders.
  List<({int category, String name, Folder? folder})> _categoryFolderMatches(AccountFavorites favorites, SiteFavoriteState state) {
    final folders = database.listFolders();
    final held = favorites.heldCategories(ignoring: state.ignored);
    final taken = state.folders.values.toSet();
    final matches = <({int category, String name, Folder? folder})>[];
    for (final category in favorites.categories) {
      if (!held.contains(category.id) || state.folders.containsKey(category.id) || category.id == state.unassigned) continue;
      final index = folders.indexWhere((folder) => folder.name == category.name && folder.id != null && !taken.contains(database.identityOfFolder(folder.id!)));
      if (index < 0) {
        matches.add((category: category.id, name: category.name, folder: null));
        continue;
      }
      final folder = folders.removeAt(index);
      taken.add(database.identityOfFolder(folder.id!));
      matches.add((category: category.id, name: category.name, folder: folder));
    }
    return matches;
  }

  /// Gives each favorites category that holds works a folder of its name, or the unlinked folder
  /// already named so, apart from the category kept for other folders. Returns the categories linked
  /// now, whose works the next merge takes from the website.
  Set<int> _linkCategoryFolders(AccountFavorites favorites, SiteFavoriteState state) {
    final linked = <int>{};
    for (final match in _categoryFolderMatches(favorites, state)) {
      final folder = match.folder ?? database.createFolder(name: match.name);
      final id = folder.id;
      if (id == null) continue;
      state.folders[match.category] = database.identityOfFolder(id);
      linked.add(match.category);
    }
    return linked;
  }

  /// A category and its folder come and go together: once a sync that read the website leaves a
  /// category without favorites and its folder empty, whichever side emptied it, the folder goes too.
  /// A smart folder stays, since its tags would be lost; an empty category is free again.
  void _dropEmptiedCategoryFolders(SiteFavoriteState state, Map<int, Set<int>> settled) {
    final used = {for (final categories in settled.values) ...categories};
    for (final MapEntry(key: category, value: identity) in {...state.folders}.entries) {
      if (used.contains(category)) continue;
      final id = database.folderIDForIdentity(identity);
      if (id == null || database.galleryIDsInFolder(id).isNotEmpty || (database.rule(identity)?.isActive ?? false)) continue;
      database.deleteFolder(id);
      state.folders.remove(category);
    }
  }

  /// Whether a folder stands for a signed-in website's favorites category. Such a folder can't be
  /// deleted while the website keeps its account and the sync is on.
  bool isSiteFavoritesFolder(int id) {
    final identity = database.identityOfFolder(id);
    return store.syncedSites.any((site) => accountHost(site) != null && (store.state(site)?.folders.containsValue(identity) ?? false));
  }

  /// Forgets a website's sync when it signs out: the folders stay as plain folders, and signing in
  /// again sets them up afresh.
  void forget(String site) {
    store.remove(site, declined: false);
    notifyListeners();
  }

  /// When each synced website's favorites were brought in, to tell those works apart later.
  List<DateTime> get setUpTimes => [for (final site in store.syncedSites) ?store.state(site)?.setUpAt];

  /// Whether any of these works is a favorite a signed-in website keeps in step with the app, so
  /// deleting it here would take it off the website too.
  bool syncsAny(Set<int> ids) => store.syncedSites.any((site) {
    final state = store.state(site);
    if (state == null || accountHost(site) == null) return false;
    return ids.any((id) => (state.baseline?.containsKey(id) ?? false) && !state.ignored.contains(id));
  });

  /// Deletes works from the library. [keepOnWebsite] leaves the synced websites' favorites as they
  /// are: those works are left alone by the sync from then on.
  void deleteSavedWorks(Set<int> ids, {required bool keepOnWebsite}) {
    if (keepOnWebsite) {
      for (final site in store.syncedSites) {
        final state = store.state(site);
        if (state == null) continue;
        final kept = ids.where((id) => state.baseline?.containsKey(id) ?? false);
        if (kept.isEmpty) continue;
        state.ignored.addAll(kept);
        store.setState(state, site);
      }
    }
    database.deleteSelectedWorks(ids);
  }

  /// Stops keeping a website's favorites and its folders the same; both keep what they hold.
  void stop(String site) {
    store.remove(site, declined: true);
    notifyListeners();
  }

  /// The category works in other folders are kept in on the website; null keeps them in the app only.
  void setUnassigned(int? category, String site) {
    final state = store.state(site);
    if (state == null) return;
    state.unassigned = category;
    store.setState(state, site);
    notifyListeners();
  }

  /// Where each saved work sits: the categories' folders it is in, or anywhere else.
  Map<int, Set<FavoritePlace>> _savedPlaces(Map<int, int> folders) {
    final categoryOf = <int, int>{};
    for (final MapEntry(:key, :value) in folders.entries) {
      final known = categoryOf[value];
      if (known == null || key < known) categoryOf[value] = key;
    }
    // A work kept only for its download is not a favorite.
    final downloads = database.downloadsFolderID();
    final saved = database.savedWorkFolders()
      ..removeWhere((id, inFolders) => downloads != null && inFolders.length == 1 && inFolders.single == downloads);
    return saved.map((id, inFolders) {
      final categories = {
        for (final folder in inFolders)
          if (categoryOf[folder] case final category?) FavoritePlace.category(category),
      };
      return MapEntry(id, categories.isEmpty ? {FavoritePlace.unassigned} : categories);
    });
  }

  /// Brings a website's favorites and its folders into step: what was added, removed or moved on
  /// one side since the last sync is done on the other. [pull] reads the website's favorites again;
  /// without it only changes made in the app are sent.
  Future<FavoriteSyncPlan?> sync(String site, {bool pull = true, AccountFavorites? remote}) async {
    if (store.state(site) == null || accountHost(site) == null) return null;
    if (!_syncing.add(site)) {
      _syncAgain[site] = (_syncAgain[site] ?? false) || pull || remote != null;
      return null;
    }
    try {
      var plan = await _syncOnce(site, pull: pull, remote: remote);
      while (_syncAgain.containsKey(site)) {
        final again = _syncAgain.remove(site)!;
        plan = await _syncOnce(site, pull: again) ?? plan;
      }
      return plan;
    } finally {
      _syncing.remove(site);
    }
  }

  /// Pull to refresh in Saved: reads every synced website's favorites again now and sends what
  /// changed in the app, waiting for a sync already running. A website read in the last half
  /// minute is not read again, so pulling repeatedly does not hammer it.
  Future<void> refresh() async {
    for (final site in ComicSites.all) {
      if (accountHost(site) == null) continue;
      try {
        if (store.state(site) == null) {
          await setUp(site);
          continue;
        }
        final last = _refreshedAt[site];
        final recent = last != null && DateTime.now().difference(last) < const Duration(seconds: 30);
        if (!recent) _refreshedAt[site] = DateTime.now();
        await sync(site, pull: !recent);
        while (_syncing.contains(site)) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      } on Object {
        // Pulling again tries again.
      }
    }
  }

  Future<FavoriteSyncPlan?> _syncOnce(String site, {bool pull = true, AccountFavorites? remote}) async {
    final state = store.state(site);
    if (state == null || accountHost(site) == null) return null;
    // A category folder that went missing is made again from the website's favorites, so the
    // website is read even when only app changes were to be sent.
    var missing = false;
    for (final MapEntry(key: category, value: identity) in {...state.folders}.entries) {
      if (database.folderIDForIdentity(identity) != null) continue;
      state.folders.remove(category);
      missing = true;
    }
    final source = _siteContent(site);
    var favorites = remote;
    if (favorites == null && (pull || missing || state.baseline == null)) favorites = await source.accountFavoriteLists();
    final Map<int, Set<int>> answer;
    var short = false;
    if (favorites != null) {
      state.exclusive = favorites.exclusive;
      state.lastPull = DateTime.now();
      // A read that stopped short, or found nothing where the last sync found several, can't
      // tell what went from the website: what it missed stays as the last sync left it.
      short = FavoriteSyncSafety.isShort(favorites, state.baseline);
      answer = short ? FavoriteSyncSafety.filled(favorites.members, state.baseline, exclusive: favorites.exclusive) : favorites.members;
      final existing = {for (final category in favorites.categories) category.id};
      if (!short) {
        // A category or list removed on the website lets its folder go; the folder keeps its
        // works, which stay in the app only from then on.
        for (final MapEntry(key: category, value: identity) in {...state.folders}.entries) {
          if (existing.contains(category)) continue;
          if (database.folderIDForIdentity(identity) case final id?) state.localOnly.addAll(database.galleryIDsInFolder(id));
          state.folders.remove(category);
        }
        if (state.unassigned case final unassigned? when !existing.contains(unassigned)) {
          state.unassigned = favorites.spareCategory(besides: state.folders.keys.toSet());
        }
      }
      // Every category holding favorites keeps a folder: one filled on the website later, or one
      // whose folder went missing, gets one now and takes its works from the website.
      final linked = _linkCategoryFolders(favorites, state);
      if (linked.isNotEmpty && state.baseline != null) {
        state.baseline = state.baseline!.map((id, categories) => MapEntry(id, categories.difference(linked)));
      }
    } else {
      answer = state.baseline ?? const {};
    }
    final readInFull = favorites != null && !short;
    final folders = <int, int>{
      for (final MapEntry(key: category, value: identity) in state.folders.entries) category: ?database.folderIDForIdentity(identity),
    };
    // Works deleted in the app only while the website was read are left alone too, and so are
    // the ones the person's other devices left alone.
    state.ignored.addAll(store.state(site)?.ignored ?? const {});
    store.mergeKept(state, site);
    // Read after the website answers, so a change made meanwhile is not lost.
    var plan = FavoriteSyncPlan.make(
      local: _savedPlaces(folders),
      remote: answer,
      base: state.baseline,
      folders: folders.keys.toSet(),
      unassigned: state.unassigned,
      localOnly: state.localOnly,
      exclusive: state.exclusive ?? true,
      ignored: state.ignored,
    );
    if (short) plan = FavoriteSyncSafety.withoutRemovals(plan, remote: answer, base: state.baseline);
    // Removals too many to be ordinary wait for the person; until then nothing changes on either side.
    if (FavoriteSyncSafety.question(plan, synced: state.baseline?.length ?? 0, approved: state.approvedRemovals) case final question?) {
      _hold(site, state, question);
      return null;
    }
    if (state.pendingRemovals case final pending?) {
      // Only a full read can tell whether the website still lacks what it lacked.
      pending.site = {};
      if (readInFull) pending.local = {};
      if (!pending.isEmpty) {
        _hold(site, state, null);
        return null;
      }
      state.pendingRemovals = null;
      if (removalAlert?.site == site) removalAlert = null;
    }
    final settled = {...plan.settled};
    state.localOnly
      ..addAll(plan.keepLocal)
      ..removeAll(plan.stopKeepingLocal);
    state.ignored.removeAll(plan.stopIgnoring);
    // A work gone from the website that sits in a category's folder and also in a folder of the
    // person's own leaves the category's folders only and stays there, in the app only from then
    // on. A work only in their own folders stands for the category kept for other folders, so it
    // follows the website as before.
    final linked = folders.values.toSet();
    final managed = {...linked};
    for (final other in store.syncedSites) {
      if (other == site) continue;
      for (final identity in (store.state(other)?.folders ?? const <int, String>{}).values) {
        if (database.folderIDForIdentity(identity) case final id?) managed.add(id);
      }
    }
    final unfiled = database.unfiledFolderID();
    if (database.downloadsFolderID() case final downloads?) managed.add(downloads);
    managed.add(unfiled);
    final staying = <int>{};
    for (final id in plan.removedHere) {
      final current = database.folderIDs(id).toSet();
      if (current.intersection(linked).isNotEmpty && current.difference(managed).isNotEmpty) staying.add(id);
    }
    state.localOnly.addAll(staying);
    // Recorded before the folders change, so those changes are not taken for new ones made by
    // hand; a work with a request still to send is recorded as the website held it until it is sent.
    state.baseline = FavoriteSyncSafety.beforeSending(settled, plan: plan, remote: answer);
    store.setState(state, site);
    var placed = false;
    for (final MapEntry(key: id, value: places) in plan.local.entries) {
      if (places.isEmpty) {
        if (staying.contains(id)) {
          database.removeWorkFromFolders(id, database.folderIDs(id).toSet().intersection(linked));
        } else {
          database.deleteWork(id);
        }
        continue;
      }
      placed = true;
      final targets = {for (final place in places) ?folders[place.category]};
      final current = database.folderIDs(id).toSet();
      if (current.isEmpty && database.getWork(id) == null) {
        // A favorite in no category's folder comes to Unfiled.
        final NativeGallery? work = source.cachedPreview(id);
        database.upsertWork(
          galleryId: id,
          folderId: targets.isEmpty ? unfiled : (targets.toList()..sort()).first,
          title: work?.title,
          artists: work?.artists.join(', '),
          language: work?.language,
          type: work?.type,
          tags: work?.tags.join(', '),
          metadataSource: 'remote',
          site: site,
          pageCount: work?.displayedPageCount,
        );
      }
      for (final target in targets.difference(current)) {
        database.addWork(id, target);
      }
      // A favorite kept only in Downloads becomes a saved one.
      if (targets.isEmpty && database.isOnlyInDownloads(id)) database.addWork(id, unfiled);
      database.removeWorkFromFolders(id, linked.intersection(current).difference(targets));
    }
    // A failed request leaves the rest for the next sync instead of asking again and again.
    var sent = 0;
    var failed = false;
    final refused = <int>{};
    for (final change in plan.site) {
      if (refused.contains(change.id)) continue;
      if (failed || sent >= sendsPerSync) {
        _setOrRemove(settled, change.id, answer[change.id]);
        continue;
      }
      if (sent > 0) await Future<void>.delayed(const Duration(milliseconds: 500));
      sent += 1;
      try {
        await source.changeAccountFavorite(change.id, category: change.category, adds: change.adds);
      } on ContentError catch (error) {
        if (change.adds && (error.kind == ContentErrorKind.galleryNotFound || error.isUnavailable(422))) {
          refused.add(change.id);
        } else {
          failed = true;
          _setOrRemove(settled, change.id, answer[change.id]);
        }
      } on Object {
        failed = true;
        _setOrRemove(settled, change.id, answer[change.id]);
      }
    }
    // A work the website won't keep stays in the app only.
    for (final id in refused) {
      state.localOnly.add(id);
      _setOrRemove(settled, id, answer[id]);
    }
    if (readInFull) _dropEmptiedCategoryFolders(state, settled);
    state.approvedRemovals = FavoriteSyncSafety.remaining(state.approvedRemovals, plan: plan, settled: settled, readInFull: readInFull);
    // Saved once the website's requests are done.
    state.baseline = settled;
    state.ignored.addAll((store.state(site)?.ignored ?? const <int>{}).difference(plan.stopIgnoring.toSet()));
    store.setState(state, site);
    if (placed) startCoverQueue?.call();
    notifyListeners();
    return plan;
  }

  /// Removals a website's favorites sync held back, shown once as an alert; settings keep asking.
  FavoriteRemovalQuestion? removalAlert;

  /// Keeps a website's favorites as they are while removals wait for the person's answer, and
  /// alerts them once to a new question.
  void _hold(String site, SiteFavoriteState state, FavoriteRemovals? question) {
    if (question != null) {
      question.alerted = state.pendingRemovals?.alerted ?? false;
      state.pendingRemovals = question;
    }
    if (state.pendingRemovals case final pending? when !pending.alerted && removalAlert == null) {
      pending.alerted = true;
      removalAlert = _question(site, pending);
    }
    store.setState(state, site);
    notifyListeners();
  }

  /// The removals a website's favorites sync holds back, waiting for the person's answer.
  FavoriteRemovalQuestion? removalQuestion(String site) {
    final pending = store.state(site)?.pendingRemovals;
    return pending == null ? null : _question(site, pending);
  }

  FavoriteRemovalQuestion _question(String site, FavoriteRemovals removals) {
    final host = SiteScope.run(site, () => MangaUrls.configuredHost);
    return FavoriteRemovalQuestion(site: site, name: host.isEmpty ? site : host, removals: removals.copy());
  }

  /// The person's answer to removals a website's favorites sync held back: make them, or keep every
  /// favorite and put back what is missing on each side. Either answer counts once; the next sync
  /// carries it out and doesn't ask about the same removals again.
  Future<void> answerRemovals(String site, {required bool remove, AccountFavorites? remote}) async {
    if (removalAlert?.site == site) {
      removalAlert = null;
      notifyListeners();
    }
    // A sync under way would save its own copy of the question over the answer.
    while (_syncing.contains(site)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    final state = store.state(site);
    final question = state?.pendingRemovals;
    if (state == null || question == null) return;
    state.pendingRemovals = null;
    if (remove) {
      final approved = state.approvedRemovals ?? FavoriteRemovals();
      approved.local.addAll(question.local);
      approved.site.addAll(question.site);
      state.approvedRemovals = approved;
    } else {
      state.baseline = FavoriteSyncSafety.keepingEverything(question, state.baseline);
    }
    store.setState(state, site);
    notifyListeners();
    await sync(site, remote: remote);
  }

  /// While the app is in front: sets up websites signed in since, reads each website's favorites
  /// again when it has not for half an hour, and sends library changes made in the app.
  Future<void> setActive(bool active) async {
    await _changes?.cancel();
    _changes = null;
    _settle?.cancel();
    if (!active) return;
    _changes = database.changes.listen((_) {
      // A moment's wait gathers a burst of changes into one sync.
      _settle?.cancel();
      _settle = Timer(const Duration(seconds: 1), _sendChanges);
    });
    for (final site in ComicSites.all) {
      if (accountHost(site) == null) continue;
      try {
        final state = store.state(site);
        if (state == null) {
          await setUp(site);
        } else if ((state.lastPull ?? DateTime(2000)).isBefore(DateTime.now().subtract(const Duration(minutes: 30)))) {
          await sync(site);
        }
      } on Object {
        // The next time the app comes to the front tries again.
      }
    }
  }

  Future<void> _sendChanges() async {
    for (final site in store.syncedSites) {
      try {
        await sync(site, pull: false);
      } on Object {
        // Left for the next change or the next time the app comes to the front.
      }
    }
  }

  @override
  void dispose() {
    _changes?.cancel();
    _settle?.cancel();
    super.dispose();
  }
}

/// What the first sync with a website's favorites would do, shown before anything changes.
class SiteFavoritesSetupOffer {
  const SiteFavoritesSetupOffer({
    required this.site,
    required this.host,
    required this.favorites,
    required this.favoriteCount,
    required this.newWorks,
    required this.filedWorks,
    required this.newFolders,
  });
  final String site;

  /// The website's address, as the person sees it.
  final String host;
  final AccountFavorites favorites;
  final int favoriteCount;

  /// Favorites the library doesn't have yet.
  final int newWorks;

  /// Saved works that would also go into a category's folder.
  final int filedWorks;

  /// Folders that would be made, one for each category without a folder of its name.
  final List<String> newFolders;
}

/// How a website's favorites start syncing.
enum SiteFavoritesSetupChoice {
  /// Brings the favorites into the library, a folder for each category.
  bringIn,

  /// Leaves the library and the website as they are, and syncs only later changes.
  keepLibrary,

  /// Doesn't sync; the website's settings can turn it on.
  off,
}
