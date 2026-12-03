import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../content/manga_urls.dart' show ContentPreferences;
import '../content/site_account.dart' show SecretStore;
import '../support/preferences.dart';
import 'video_models.dart';
import 'video_sources.dart';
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
  /// One sign-in for each connected website, kept under its address; the chosen website's unless named.
  static String get _domain => VideoSources.currentDomain;
  static String _key(String domain) => 'video.account.$domain';

  /// The device's secure storage, set at launch; tests and fixture runs keep the sign-in in memory.
  static SecretStore? store;
  static final _cached = <String, Map<String, String>>{};

  /// Counts sign-ins and sign-outs, so Settings and the website client follow them.
  static final changes = ValueNotifier<int>(0);

  /// Kept beside the cookies, under a key no cookie can have.
  static const _nameKey = '@account';

  /// What every request to the chosen website carries.
  static Map<String, String> get cookies => cookiesFor(_domain);

  /// What every request to one website carries.
  static Map<String, String> cookiesFor(String domain) => {
    for (final MapEntry(:key, :value) in _stored(domain).entries)
      if (!key.startsWith('@')) key: value,
  };

  static Map<String, String> _stored(String domain) {
    final key = _key(domain);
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
  static String? get name => _stored(_domain)[_nameKey];

  static void setName(String name) {
    final domain = _domain;
    final value = Map.of(_stored(domain));
    if (value.isEmpty || value[_nameKey] == name) return;
    value[_nameKey] = name;
    _store(domain, value);
  }

  /// The website's cookies among everything a browser holds: its own domain only, nothing that has run out.
  static Map<String, String> usable(List<VideoCookie> all, {DateTime? now, String? domain}) {
    final time = now ?? DateTime.now();
    final own = domain ?? _domain;
    final result = <String, String>{};
    for (final cookie in all) {
      final expires = cookie.expires;
      if (!VideoSite.owns(cookie.domain, own) ||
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
        VideoCookie(name: part.substring(0, equals).trim(), value: part.substring(equals + 1).trim(), domain: domain ?? _domain),
  ];

  /// Keeps a sign-in; false when the browser held nothing of the website's.
  static bool signIn(List<VideoCookie> all, {String? name}) {
    final domain = _domain;
    final value = usable(all, domain: domain);
    if (value.isEmpty) return false;
    if (name != null && name.isNotEmpty) value[_nameKey] = name;
    _store(domain, value);
    return true;
  }

  static void signOut() => _store(_domain, const {});

  static void _store(String domain, Map<String, String> value) {
    final key = _key(domain);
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

  /// Which folder each of the account's lists fills (`"<siteID>|<listID>"` → folder id).
  static const foldersKey = 'video.import.folders';

  /// The import under way for each website (by its id). One asked for while another runs waits for it
  /// and then runs, so a request is never dropped and the website is never read twice at once.
  static final Map<String, Future<({int videos, int people})>> _running = {};

  /// [newOnly] (pull to refresh): reads each list from its first page only until a page brings nothing
  /// new, and leaves subscriptions alone. Each of the account's favorite lists fills a folder of its
  /// own, the same one on every import (the default list's is named [folderName]). [favorites] and
  /// [subscriptions] stand in for the reader's own (one default list), as tests and older callers hand them.
  static Future<({int videos, int people})> run({
    required VideoStore store,
    required String folderName,
    VideoSiteClient? client,
    Future<VideoPage> Function(int page)? favorites,
    Future<List<VideoPerson>> Function()? subscriptions,
    Duration pause = const Duration(milliseconds: 1500),
    String? site,
    bool newOnly = false,
    Preferences? defaults,
    math.Random? random,
  }) {
    final key = site ?? store.selectedSite?.id ?? '';
    final reader = client ?? (store.selectedSite == null ? VideoSources.current : VideoSources.client(store.selectedSite!));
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
        return await _importOnce(
          site: key,
          client: reader,
          store: store,
          folderName: folderName,
          favorites: favorites,
          subscriptions: subscriptions,
          pause: pause,
          newOnly: newOnly,
          defaults: defaults ?? ContentPreferences.defaults,
          random: random ?? math.Random(),
        );
      } finally {
        if (identical(_running[key], task)) _running.remove(key);
      }
    }();
    _running[key] = task;
    return task;
  }

  /// A pause between two pages, a little different each time, as a person's would be.
  static Future<void> _rest(Duration pause, math.Random random) async {
    if (pause <= Duration.zero) return;
    await Future<void>.delayed(pause * (1 + random.nextDouble()));
  }

  static Map<String, String> _folders(Preferences defaults) {
    final raw = defaults.string(foldersKey);
    if (raw == null) return {};
    try {
      return {for (final MapEntry(:key, :value) in (jsonDecode(raw) as Map).entries) '$key': '$value'};
    } on Object {
      return {};
    }
  }

  static Future<({int videos, int people})> _importOnce({
    required String site,
    required VideoSiteClient client,
    required VideoStore store,
    required String folderName,
    required Future<VideoPage> Function(int page)? favorites,
    required Future<List<VideoPerson>> Function()? subscriptions,
    required Duration pause,
    required bool newOnly,
    required Preferences defaults,
    required math.Random random,
  }) async {
    var videos = 0, people = 0;
    final lists = favorites != null ? const [VideoFavoriteList(id: 'favorites', name: '', path: '', isDefault: true)] : await client.favoriteLists();
    final folders = _folders(defaults);
    for (final (number, list) in lists.indexed) {
      if (number > 0) await _rest(pause, random);
      final place = '$site|${list.id}';
      final known = folders[place];
      var folder = known == null ? null : store.folders.where((folder) => folder.id == known).firstOrNull;
      for (var page = 1; page <= pageLimit; page++) {
        final listed = favorites != null ? await favorites(page) : await client.favorites(list, page);
        var added = 0;
        // A favorite kept only in Downloads is not saved yet: it moves to the favorites' folder.
        for (final item in listed.items) {
          if (store.isSaved(item)) continue;
          if (folder == null) {
            final name = list.isDefault || list.name.isEmpty ? folderName : list.name;
            folder = store.folders.where((folder) => folder.name == name).firstOrNull ?? store.addFolder(name);
            if (folder != null) {
              folders[place] = folder.id;
              defaults.set(foldersKey, jsonEncode(folders));
            }
          }
          store.save(item, folderID: folder?.id ?? '', readsPage: false);
          videos++;
          added++;
        }
        if (!listed.hasMore || listed.items.isEmpty || (newOnly && added == 0)) break;
        await _rest(pause, random);
      }
    }
    if (newOnly) return (videos: videos, people: 0);
    await _rest(pause, random);
    final found = subscriptions != null ? await subscriptions() : await client.subscriptions();
    for (final person in found) {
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
    VideoSiteClient? client,
    Future<VideoPage> Function(int page)? favorites,
    Future<List<VideoPerson>> Function()? subscriptions,
  }) async {
    final site = store.selectedSite;
    if (site == null || !VideoAccount.isSignedIn || !mayRead(site.id)) return;
    try {
      await VideoAccountImport.run(
        store: store,
        folderName: folderName,
        client: client,
        favorites: favorites,
        subscriptions: subscriptions,
        site: site.id,
        newOnly: true,
      );
    } on Object {
      // Pulled again later, it is read again.
    }
  }
}
