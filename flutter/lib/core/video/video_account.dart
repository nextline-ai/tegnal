import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../content/site_account.dart' show SecretStore;
import 'tube_parser.dart';
import 'video_models.dart';
import 'video_store.dart';

/// One cookie a browser holds, as much of it as deciding whether to keep it needs.
class VideoCookie {
  const VideoCookie({required this.name, required this.value, required this.domain, this.expires});
  final String name;
  final String value;
  final String domain;
  final DateTime? expires;
}

/// The website account video mode is signed in with (`VideoAccount.swift`): the cookies the website's own
/// sign-in page set, kept in the device's secure storage and sent with every page request. The app never
/// sees the password; it is typed into the website's page.
abstract final class VideoAccount {
  /// One sign-in for each connected website, kept under its address.
  static String get _key => 'video.account.${TubeParser.domain}';

  /// The device's secure storage, set at launch; tests and fixture runs keep the sign-in in memory.
  static SecretStore? store;
  static final _cached = <String, Map<String, String>>{};

  /// Counts sign-ins and sign-outs, so Settings and the website client follow them.
  static final changes = ValueNotifier<int>(0);

  /// Kept beside the cookies, under a key no cookie can have.
  static const _nameKey = '@account';

  /// What every request carries.
  static Map<String, String> get cookies => {
    for (final MapEntry(:key, :value) in _stored.entries)
      if (!key.startsWith('@')) key: value,
  };

  static Map<String, String> get _stored {
    final key = _key;
    final cached = _cached[key];
    if (cached != null) return cached;
    var value = <String, String>{};
    final raw = store?.read(key);
    if (raw != null) {
      try {
        value = {for (final MapEntry(:key, :value) in (jsonDecode(raw) as Map).entries) '$key': '$value'};
      } on Object {
        value = {};
      }
    }
    return _cached[key] = value;
  }

  static bool get isSignedIn => cookies.isNotEmpty;

  /// The account's name in its page address, when the sign-in page showed it.
  static String? get name => _stored[_nameKey];

  static void setName(String name) {
    final value = Map.of(_stored);
    if (value.isEmpty || value[_nameKey] == name) return;
    value[_nameKey] = name;
    _store(value);
  }

  /// The website's cookies among everything a browser holds: its own domain only, nothing that has run out.
  static Map<String, String> usable(List<VideoCookie> all, {DateTime? now}) {
    final time = now ?? DateTime.now();
    final result = <String, String>{};
    for (final cookie in all) {
      final expires = cookie.expires;
      if (!TubeParser.isOwn(cookie.domain) ||
          cookie.value.isEmpty ||
          cookie.value == 'deleted' ||
          cookie.name.length > 100 ||
          cookie.value.length > 4096 ||
          (expires != null && !expires.isAfter(time))) {
        continue;
      }
      result[cookie.name] = cookie.value;
    }
    return result;
  }

  /// The cookies of an Android web view's `Cookie` header for the website's own address: the system
  /// gives only that site's cookies that have not run out.
  static List<VideoCookie> fromHeader(String? header, {String? domain}) => [
    for (final part in (header ?? '').split(';'))
      if (part.indexOf('=') case final equals when equals > 0)
        VideoCookie(name: part.substring(0, equals).trim(), value: part.substring(equals + 1).trim(), domain: domain ?? TubeParser.domain),
  ];

  /// Keeps a sign-in; false when the browser held nothing of the website's.
  static bool signIn(List<VideoCookie> all, {String? name}) {
    final value = usable(all);
    if (value.isEmpty) return false;
    if (name != null && name.isNotEmpty) value[_nameKey] = name;
    _store(value);
    return true;
  }

  static void signOut() => _store(const {});

  static void _store(Map<String, String> value) {
    final key = _key;
    _cached[key] = Map.of(value);
    store?.write(key, value.isEmpty ? null : jsonEncode(value));
    changes.value++;
  }

  /// For tests: forgets what was read.
  @visibleForTesting
  static void reset({SecretStore? to}) {
    store = to;
    _cached.clear();
  }
}

/// Brings the account's favorites and subscriptions into the library. Pages are read one after
/// another with a pause between them, and no more than a set number in one go, so the website
/// is never read in bulk.
abstract final class VideoAccountImport {
  /// Pages of favorites read in one import; each holds a few dozen videos.
  static const pageLimit = 15;

  /// The import under way for each website (by its id). One asked for while another runs waits for it
  /// and then runs, so a request is never dropped and the website is never read twice at once.
  static final Map<String, Future<({int videos, int people})>> _running = {};

  /// [newOnly] (pull to refresh): reads favorites from the first page only until a page brings nothing
  /// new, and leaves subscriptions alone.
  static Future<({int videos, int people})> run({
    required VideoStore store,
    required String folderName,
    required Future<VideoPage> Function(int page) favorites,
    required Future<List<VideoPerson>> Function() subscriptions,
    Duration pause = const Duration(milliseconds: 1500),
    String? site,
    bool newOnly = false,
  }) {
    final key = site ?? store.selectedSite?.id ?? '';
    final previous = _running[key];
    late final Future<({int videos, int people})> task;
    task = () async {
      if (previous != null) {
        try {
          await previous;
        } on Object {
          // The one before failed; this one still runs.
        }
      }
      try {
        return await _importOnce(store: store, folderName: folderName, favorites: favorites, subscriptions: subscriptions, pause: pause, newOnly: newOnly);
      } finally {
        if (identical(_running[key], task)) _running.remove(key);
      }
    }();
    _running[key] = task;
    return task;
  }

  static Future<({int videos, int people})> _importOnce({
    required VideoStore store,
    required String folderName,
    required Future<VideoPage> Function(int page) favorites,
    required Future<List<VideoPerson>> Function() subscriptions,
    required Duration pause,
    required bool newOnly,
  }) async {
    var videos = 0, people = 0;
    VideoFolder? folder;
    for (var page = 1; page <= pageLimit; page++) {
      final listed = await favorites(page);
      var added = 0;
      // A favorite kept only in Downloads is not saved yet: it moves to the favorites' folder.
      for (final item in listed.items) {
        if (store.isSaved(item)) continue;
        folder ??= store.addFolder(folderName);
        store.save(item, folderID: folder?.id ?? '', readsPage: false);
        videos++;
        added++;
      }
      if (!listed.hasMore || listed.items.isEmpty || (newOnly && added == 0)) break;
      await Future<void>.delayed(pause);
    }
    if (newOnly) return (videos: videos, people: 0);
    await Future<void>.delayed(pause);
    for (final person in await subscriptions()) {
      if (store.isFollowing(person)) continue;
      store.toggleFollow(person);
      people++;
    }
    return (videos: videos, people: people);
  }
}

/// Pull to refresh in video mode's Saved: the signed-in website's favorites read again for what is new.
/// A website read in the last half minute is not read again, so pulling repeatedly does not hammer it.
class VideoLibraryRefresh {
  static final shared = VideoLibraryRefresh();
  static const interval = Duration(seconds: 30);
  final Map<String, DateTime> _readAt = {};

  /// Whether a website's favorites may be read now; true notes the read.
  bool mayRead(String site, {DateTime? now}) {
    final time = now ?? DateTime.now();
    final last = _readAt[site];
    if (last != null && time.difference(last) < interval) return false;
    _readAt[site] = time;
    return true;
  }

  Future<void> refreshFavorites({
    required VideoStore store,
    required String folderName,
    required Future<VideoPage> Function(int page) favorites,
    required Future<List<VideoPerson>> Function() subscriptions,
  }) async {
    final site = store.selectedSite;
    if (site == null || !VideoAccount.isSignedIn || !mayRead(site.id)) return;
    try {
      await VideoAccountImport.run(store: store, folderName: folderName, favorites: favorites, subscriptions: subscriptions, site: site.id, newOnly: true);
    } on Object {
      // Pulled again later, it is read again.
    }
  }
}
