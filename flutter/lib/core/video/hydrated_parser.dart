import 'dart:convert';

import 'video_markup.dart';
import 'video_models.dart';
import 'video_sources.dart';

/// One object of a page's state.
typedef HydratedObject = Map<String, Object?>;

HydratedObject? _map(Object? value) => value is Map ? value.cast<String, Object?>() : null;
List<HydratedObject> _maps(Object? value) => value is List ? [for (final row in value) ?_map(row)] : const [];

/// Every element is an object: what `as? [[String: Any]]` accepts on iOS.
List<HydratedObject>? _allMaps(Object? value) =>
    value is List && value.every((row) => row is Map) ? [for (final row in value) (row as Map).cast<String, Object?>()] : null;

/// Reads the hydrated kind of video website (`HydratedParser.swift`): every page ships its whole state as
/// one JSON object (`window.initials = {…}`), its lists as `videoThumbProps`, and its stream addresses
/// hidden as hex ([HydratedCipher]).
class HydratedParser {
  const HydratedParser({required this.base});

  /// The website's home address, "https://host".
  final String base;

  static final _engine = VideoEngine.hydrated.name;

  // MARK: Addresses

  /// The address of a list. [page] is 1-based, as the website counts.
  String feedURL(VideoFeedRequest request, int page) {
    final next = page > 1 ? '/$page' : '';
    switch (request.scope) {
      case VideoHomeScope():
        return page > 1 ? VideoMarkup.address(base, next) : base;
      case VideoBrowseScope():
        final period = switch (request.period) {
          VideoPeriod.week => '/weekly',
          VideoPeriod.month => '/monthly',
          _ => '',
        };
        return switch (request.sort) {
          VideoSort.newest => VideoMarkup.address(base, '/newest$next'),
          VideoSort.topRated => VideoMarkup.address(base, '/best$period$next'),
          VideoSort.mostViewed => VideoMarkup.address(base, '/most-viewed$period$next'),
          _ => page > 1 ? VideoMarkup.address(base, next) : base,
        };
      case VideoCategoryScope(:final category):
        return VideoMarkup.address(base, '/categories/${VideoMarkup.escaped(category.id, path: true)}$next');
      case VideoSearchScope(:final text):
        final words = text.trim().split(RegExp(r'\s+')).where((word) => word.isNotEmpty).map((word) => VideoMarkup.escaped(word, path: true)).join('+');
        final query = <(String, String)>[];
        const sorts = {VideoSort.newest: 'newest', VideoSort.mostViewed: 'views', VideoSort.topRated: 'best', VideoSort.longest: 'longest'};
        if (sorts[request.sort] case final sort?) query.add(('sort', sort));
        const periods = {VideoPeriod.day: 'latest', VideoPeriod.week: 'weekly', VideoPeriod.month: 'monthly', VideoPeriod.year: 'yearly'};
        if (periods[request.period] case final period?) query.add(('date', period));
        switch (request.length) {
          case VideoLength.any:
            break;
          case VideoLength.short:
            query.add(('max-duration', '10'));
          case VideoLength.medium:
            query
              ..add(('min-duration', '10'))
              ..add(('max-duration', '30'));
          case VideoLength.long:
            query.add(('min-duration', '30'));
        }
        if (request.hdOnly) query.add(('quality', '720p'));
        if (page > 1) query.add(('page', '$page'));
        return VideoMarkup.address(base, '/search/$words', query);
      case VideoPersonScope(:final person):
        final slug = VideoMarkup.escaped(person.slug, path: true);
        final newest = request.sort == VideoSort.newest && person.kind != VideoPersonKind.user ? '/newest' : '';
        return switch (person.kind) {
          VideoPersonKind.user => VideoMarkup.address(base, '/users/$slug/videos$next'),
          VideoPersonKind.pornstar => VideoMarkup.address(base, '/pornstars/$slug$newest$next'),
          VideoPersonKind.model => VideoMarkup.address(base, '/creators/$slug$newest$next'),
          VideoPersonKind.channel => VideoMarkup.address(base, '/channels/$slug$newest$next'),
        };
    }
  }

  String videoURL(String key) => VideoMarkup.address(base, '/videos/${VideoMarkup.escaped(key, path: true)}');
  String get categoriesURL => VideoMarkup.address(base, '/categories');
  String suggestionsURL(String text) => VideoMarkup.address(base, '/api/front/search/suggest', [('searchValue', text), ('searchScope', 'video')]);
  String profileURL(VideoPerson person) => feedURL(VideoFeedRequest(scope: VideoPersonScope(person)), 1);

  // MARK: The page's state

  /// The JSON object every page carries.
  static HydratedObject? initials(String html) => _map(VideoMarkup.json(r'window\.initials\s*=\s*', html));

  // MARK: Lists

  VideoPage page(String html) {
    final state = initials(html);
    if (state == null) {
      if (isPage(html)) return const VideoPage(items: [], hasMore: false);
      throw VideoError.unreadable;
    }
    final items = _unique([for (final row in mainList(state)) ?_item(row)]);
    var hasMore = false;
    int? total;
    final numbered = _find(state, (object) => object['lastPageNumber'] != null && object['currentPageNumber'] != null);
    final pagination = _map(state['pagination']);
    if (numbered != null) {
      hasMore = (VideoMarkup.integer(numbered['currentPageNumber']) ?? 1) < (VideoMarkup.integer(numbered['lastPageNumber']) ?? 1);
    } else if (pagination != null) {
      hasMore =
          VideoMarkup.integer(pagination['next']) != null ||
          (VideoMarkup.integer(pagination['active']) ?? 1) < (VideoMarkup.integer(pagination['maxPages']) ?? 1);
    } else {
      hasMore = items.length >= 30;
    }
    final summary = _map(state['searchTitleSummaryComponent']);
    if (summary != null) total = VideoMarkup.integer(summary['videosCount'] ?? summary['count']);
    return VideoPage(items: items, hasMore: hasMore && items.isNotEmpty, total: total);
  }

  /// The page's own list: the largest list of videos it carries, from its known places first.
  static List<HydratedObject> mainList(HydratedObject state) {
    const known = [
      ['searchResult', 'videoThumbProps'],
      ['layoutPage', 'videoListProps', 'videoThumbProps'],
      ['pagesCategoryComponent', 'trendingVideoListProps', 'videoThumbProps'],
      ['videoListComponent', 'videoThumbProps'],
      ['favoritesVideoListComponent', 'videoThumbProps'],
    ];
    for (final path in known) {
      Object? value = state;
      for (final key in path) {
        value = _map(value)?[key];
      }
      final rows = _allMaps(value);
      if (rows != null && rows.isNotEmpty) return rows;
    }
    final lists = <List<HydratedObject>>[];
    _collect(state, 0, (key, rows) {
      if (key == 'videoThumbProps') lists.add(rows);
    });
    if (lists.isEmpty) return const [];
    return lists.reduce((a, b) => b.length > a.length ? b : a);
  }

  VideoItem? _item(HydratedObject row) {
    final page = VideoMarkup.string(row['pageURL']);
    final key = page == null ? null : HydratedParser.key(page);
    if (key == null) return null;
    final title = VideoMarkup.decode(VideoMarkup.string(row['title']) ?? '');
    if (title.isEmpty) return null;
    final item = VideoItem(site: _engine, key: key, title: title);
    item.thumbnailURL = VideoMarkup.link(VideoMarkup.string(row['thumbURL']) ?? VideoMarkup.string(row['imageURL']), base);
    item.previewURL = [row['trailerFallbackUrl'], row['trailerURL']]
        .map(VideoMarkup.string)
        .whereType<String>()
        .where((url) => !url.contains('.av1.'))
        .map((url) => VideoMarkup.clip(url, base))
        .whereType<String>()
        .firstOrNull;
    item.duration = VideoMarkup.integer(row['duration']) ?? 0;
    item.views = VideoMarkup.integer(row['views']);
    final created = VideoMarkup.integer(row['created']);
    if (created != null && created > 0) item.added = VideoMarkup.ago(DateTime.fromMillisecondsSinceEpoch(created * 1000));
    item.isHD = VideoMarkup.flag(row['isHD']) || VideoMarkup.flag(row['isFHD']) || VideoMarkup.flag(row['isUHD']);
    final landing = _map(row['landing']);
    if (landing != null) item.uploader = _person(VideoMarkup.string(landing['link']), VideoMarkup.string(landing['name']) ?? '');
    return item;
  }

  // MARK: One video

  VideoDetail detail(String html, String key) {
    if (html.contains('id="videoClosed"')) throw VideoError.removed;
    final state = initials(html);
    if (state == null) throw isPage(html) ? VideoError.removed : VideoError.unreadable;
    final model = _map(state['videoModel']) ?? const {};
    final detail = VideoDetail(
      item: VideoItem(site: _engine, key: key, title: ''),
    );
    final sources = _map(_map(state['xplayerSettings'])?['sources']) ?? const {};
    final masters = <String>[];
    final hls = _map(sources['hls']);
    if (hls != null) {
      for (final codec in const ['h264', 'url']) {
        final entry = hls[codec];
        final text = _map(entry) != null ? VideoMarkup.string(_map(entry)!['url']) : VideoMarkup.string(entry);
        final decoded = text == null ? null : HydratedCipher.address(text);
        final url = VideoMarkup.link(decoded, base);
        if (url != null) masters.add(url);
      }
    }
    // The plain-file list's "auto" entry is the same kind of playlist; its files are tied to the visit's address and refused.
    for (final entry in _maps(_map(sources['standard'])?['h264'])) {
      final raw = VideoMarkup.string(entry['url']);
      final text = raw == null ? null : HydratedCipher.address(raw);
      if (text == null || !text.contains('.m3u8')) continue;
      final url = VideoMarkup.link(text, base);
      if (url != null) masters.add(url);
    }
    final seen = <String>{};
    detail.streams = [
      for (final url in masters)
        if (seen.add(url)) VideoStream(kind: VideoStreamKind.hls, height: 0, width: 0, url: url),
    ];
    if (detail.streams.isEmpty) {
      if (model.isEmpty) throw VideoError.unreadable;
      final status = VideoMarkup.integer(model['status']);
      if (status != null && status != 2) throw VideoError.removed;
      throw VideoError.membersOnly;
    }

    final item = detail.item;
    item.title = VideoMarkup.decode(VideoMarkup.string(model['title']) ?? VideoMarkup.string(state['videoTitle']) ?? '');
    item.thumbnailURL = VideoMarkup.link(VideoMarkup.string(model['thumbURL']), base);
    item.duration = VideoMarkup.integer(model['duration']) ?? 0;
    item.views = VideoMarkup.integer(model['views']);
    item.isHD = VideoMarkup.flag(model['isHD']) || VideoMarkup.flag(model['isFHD']) || VideoMarkup.flag(model['isUHD']);
    item.previewURL = VideoMarkup.clip(VideoMarkup.string(model['trailerURL']), base);
    final created = VideoMarkup.integer(model['created']);
    if (created != null && created > 0) {
      final date = DateTime.fromMillisecondsSinceEpoch(created * 1000);
      detail.uploaded = date;
      item.added = VideoMarkup.ago(date);
    }
    final rating = _map(_map(state['ratingComponent'])?['ratingModel']) ?? _map(model['rating']) ?? const {};
    detail.likes = VideoMarkup.integer(rating['likes']);
    detail.dislikes = VideoMarkup.integer(rating['dislikes']);
    item.rating = VideoMarkup.integer(rating['value']);
    final channel = _map(model['channelModel']);
    final author = _map(model['author']);
    final channelLink = channel == null ? null : VideoMarkup.string(channel['channelURL']);
    final authorLink = author == null ? null : VideoMarkup.string(author['pageURL']);
    if (channel != null && channelLink != null) {
      item.uploader = _person(channelLink, VideoMarkup.string(channel['channelName']) ?? '');
      item.uploader?.avatarURL = VideoMarkup.link(VideoMarkup.string(channel['siteLogoURL']), base);
    } else if (author != null && authorLink != null) {
      item.uploader = _person(authorLink, VideoMarkup.string(author['name']) ?? '');
      item.uploader?.verified = VideoMarkup.flag(author['verified']);
    }
    for (final tag in _maps(_map(state['videoTagsComponent'])?['tags'])) {
      final name = VideoMarkup.decode(VideoMarkup.string(tag['nameEn']) ?? VideoMarkup.string(tag['name']) ?? '');
      if (name.isEmpty) continue;
      if (VideoMarkup.flag(tag['isPornstar']) || VideoMarkup.flag(tag['isCeleb']) || VideoMarkup.flag(tag['isCreator'])) {
        final person = _person(VideoMarkup.string(tag['url']), VideoMarkup.string(tag['name']) ?? name);
        if (person != null) {
          person.avatarURL = VideoMarkup.link(VideoMarkup.string(tag['thumbUrl']), base);
          if (!detail.performers.any((other) => other.id == person.id)) detail.performers.add(person);
        }
      } else if (VideoMarkup.flag(tag['isCategory']) && VideoMarkup.string(tag['slug']) != null) {
        final slug = VideoMarkup.string(tag['slug'])!;
        if (!detail.categories.any((category) => category.id == slug)) detail.categories.add(VideoCategory(id: slug, name: name));
      } else if (VideoMarkup.flag(tag['isTag'])) {
        if (!detail.tags.contains(name)) detail.tags.add(name);
      }
    }
    final related = _allMaps(_map(_map(_map(state['relatedVideosComponent'])?['videoTabInitialData'])?['videoListProps'])?['videoThumbProps']) ?? const [];
    detail.related = _unique([for (final row in related) ?_item(row)]).where((item) => item.key != key).toList();
    return detail;
  }

  List<VideoCategory> categories(String html) {
    final state = initials(html);
    if (state == null) throw VideoError.unreadable;
    final seen = <String>{};
    final result = <VideoCategory>[];
    _collectObjects(state, 0, (row) {
      final link = VideoMarkup.string(row['url']);
      final slug = link == null ? null : VideoMarkup.first(r'/categories/([^/?#]+)$', link);
      final name = VideoMarkup.string(row['name']);
      if (slug == null || name == null || !seen.add(slug)) return;
      final category = VideoCategory(id: _percentDecoded(slug), name: VideoMarkup.decode(name));
      category.imageURL = VideoMarkup.link(VideoMarkup.string(row['thumb'] ?? row['thumbUrl'] ?? row['imageURL']), base);
      category.count = VideoMarkup.integer(row['count'] ?? row['videosCount']);
      result.add(category);
    });
    if (result.isEmpty) throw VideoError.unreadable;
    return result;
  }

  VideoSuggestions suggestions(List<int> json) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(json, allowMalformed: true));
    } on FormatException {
      throw VideoError.unreadable;
    }
    final rows = _allMaps(decoded);
    if (rows == null) throw VideoError.unreadable;
    final result = VideoSuggestions();
    for (final row in rows) {
      final plain = VideoMarkup.string(row['plainText']);
      final text = plain == null ? '' : VideoMarkup.decode(plain);
      if (text.isEmpty) continue;
      if (VideoMarkup.string(row['type2']) == 'search') {
        if (!result.queries.contains(text)) result.queries.add(text);
      } else if (_person(VideoMarkup.string(row['link']), text) case final person?) {
        person.avatarURL = VideoMarkup.link(VideoMarkup.string(row['avatar']), base);
        if (!result.people.any((other) => other.id == person.id)) result.people.add(person);
      }
    }
    return result;
  }

  VideoPerson profile(String html, VideoPerson original) {
    final person = original.copy();
    final picture = VideoMarkup.first(r'<meta\b[^>]*property="og:image"[^>]*content="([^"]+)"', html);
    if (picture != null) person.avatarURL = VideoMarkup.link(picture, base) ?? person.avatarURL;
    final state = initials(html);
    if (state != null) {
      final model = _find(state, (object) {
        final name = object['modelName'];
        return object['subscribers'] != null && (name is! String || name.endsWith('subscriptionModel')) && object['id'] != null;
      });
      final count = model == null ? null : VideoMarkup.integer(model['subscribers']);
      if (count != null) person.subscribers = VideoMarkup.short(count);
    }
    return person;
  }

  // MARK: The signed-in account

  String get signInURL => VideoMarkup.address(base, '/login');
  VideoFavoriteList get favoritesList => const VideoFavoriteList(id: 'favorites', name: '', path: '/my/favorites/videos', isDefault: true);
  String get subscriptionsURL => VideoMarkup.address(base, '/my/subscriptions');

  /// The account's own favorite lists beyond the default one, when its favorites page names them.
  List<VideoFavoriteList> favoriteLists(String html) {
    final lists = [favoritesList];
    final state = initials(html);
    if (state == null) return lists;
    _collectObjects(state, 0, (row) {
      final model = row['modelName'];
      if (model is! String || !model.toLowerCase().contains('collection')) return;
      final id = VideoMarkup.string(row['id']);
      final name = VideoMarkup.string(row['name'] ?? row['title']);
      if (id == null || name == null || VideoMarkup.flag(row['default']) || VideoMarkup.flag(row['isWatchLater'])) return;
      if (lists.any((list) => list.id == id)) return;
      final link = VideoMarkup.string(row['url'] ?? row['pageURL'] ?? row['link']);
      final path = link == null ? null : Uri.tryParse(link)?.path;
      lists.add(VideoFavoriteList(id: id, name: VideoMarkup.decode(name), path: path == null || path.isEmpty ? '/my/favorites/videos/$id' : path));
    });
    return lists;
  }

  String favoritesURL(VideoFavoriteList list, int page) => VideoMarkup.address(base, page > 1 ? '${list.path}/$page' : list.path);

  List<VideoPerson> subscriptions(String html) {
    final seen = <String>{};
    final people = <VideoPerson>[];
    final links = [
      ...VideoMarkup.matches(
        r'''"(?:link|url|pageURL)"\s*:\s*"((?:https?:\\?/\\?/[^"/]+)?\\?/(?:pornstars|creators|channels|users)\\?/[^"\\/?#]+)"\s*,[^}]*?"name"\s*:\s*"([^"]*)"''',
        html,
      ),
      ...VideoMarkup.matches(r'<a\b[^>]*href="((?:https?://[^"/]+)?/(?:pornstars|creators|channels|users)/[^"/?#]+)"[^>]*>(.*?)</a>', html),
    ];
    for (final m in links) {
      final person = _person(m[1].replaceAll(r'\/', '/'), VideoMarkup.plainText(m[2]));
      if (person == null || !seen.add(person.id)) continue;
      people.add(person);
    }
    return people;
  }

  /// The account's name in its page address, from a link to `/users/<name>` in a signed-in page.
  static String? accountName(String link) {
    final raw = VideoMarkup.first('/users/([^/?#"\']+)', link);
    if (raw == null) return null;
    final name = _percentDecoded(raw);
    return name.isEmpty || name.length > 100 ? null : name;
  }

  // MARK: Small readers

  /// The website's key for a video: the end of its page address ("…/videos/some-title-abC12" → "abC12").
  static String? key(String page) {
    final path = Uri.tryParse(page)?.path ?? page;
    final movie = VideoMarkup.first(r'/movies/([0-9A-Za-z]+)/', path);
    if (movie != null) return movie;
    final last = VideoMarkup.first(r'/videos/([^/?#]+)', path);
    if (last == null) return null;
    final id = last.split('-').last;
    return id.isEmpty ? null : id;
  }

  VideoPerson? _person(String? link, String name) {
    if (link == null) return null;
    final m = VideoMarkup.matches(r'^(?:https?://[^/]+)?/(pornstars|creators|channels|users|celebrities)/([^/?#]+)', link).firstOrNull;
    if (m == null) return null;
    final kind = switch (m[1].toLowerCase()) {
      'pornstars' || 'celebrities' => VideoPersonKind.pornstar,
      'creators' => VideoPersonKind.model,
      'channels' => VideoPersonKind.channel,
      _ => VideoPersonKind.user,
    };
    final slug = _percentDecoded(m[2]);
    return VideoPerson(kind: kind, slug: slug, name: name.isEmpty ? slug : VideoMarkup.decode(name));
  }

  static String _percentDecoded(String text) {
    try {
      return Uri.decodeComponent(text);
    } on Object {
      return text;
    }
  }

  static List<VideoItem> _unique(List<VideoItem> items) {
    final seen = <String>{};
    return items.where((item) => seen.add(item.key)).toList();
  }

  static HydratedObject? _find(Object? value, bool Function(HydratedObject object) test, [int depth = 0]) {
    if (depth >= 12) return null;
    if (value is Map) {
      final object = value.cast<String, Object?>();
      if (test(object)) return object;
      for (final child in object.values) {
        final found = _find(child, test, depth + 1);
        if (found != null) return found;
      }
    } else if (value is List) {
      for (final child in value.take(200)) {
        final found = _find(child, test, depth + 1);
        if (found != null) return found;
      }
    }
    return null;
  }

  static void _collect(Object? value, int depth, void Function(String key, List<HydratedObject> rows) found) {
    if (depth >= 12 || value is! Map) return;
    for (final MapEntry(:key, value: child) in value.cast<String, Object?>().entries) {
      final rows = _allMaps(child);
      if (rows != null && rows.isNotEmpty && rows.first['pageURL'] != null) {
        found(key, rows);
      } else {
        _collect(child, depth + 1, found);
      }
    }
  }

  static void _collectObjects(Object? value, int depth, void Function(HydratedObject row) found) {
    if (depth >= 14) return;
    if (value is Map) {
      final object = value.cast<String, Object?>();
      found(object);
      for (final child in object.values) {
        _collectObjects(child, depth + 1, found);
      }
    } else if (value is List) {
      for (final child in value) {
        _collectObjects(child, depth + 1, found);
      }
    }
  }

  // MARK: Recognizing

  static bool isPage(String html) {
    const marks = ['window.initials', 'id="initials-script"', 'xplayerSettings', 'thumb-list__item', 'videoThumbProps'];
    return marks.where(html.contains).length >= 2;
  }
}

/// The website writes its stream addresses as hex (`HydratedCipher` in `HydratedParser.swift`): the first
/// byte names one of seven number generators, the next four (little-endian) seed it, and every byte
/// after is the text's byte XOR the generator's next low byte. The arithmetic is 32-bit and wraps, as
/// in the page's own script; ported from yt-dlp's `_ByteGenerator` (Unlicense).
abstract final class HydratedCipher {
  /// The text a hex value hides, or null when it is not one (too short, not hex, an unknown generator).
  static String? decode(String hex) {
    if (hex.length < 12 || hex.length.isOdd) return null;
    final bytes = <int>[];
    for (var index = 0; index < hex.length; index += 2) {
      final byte = int.tryParse(hex.substring(index, index + 2), radix: 16);
      if (byte == null) return null;
      bytes.add(byte);
    }
    if (bytes.length <= 5 || bytes[0] < 1 || bytes[0] > 7) return null;
    final seed = bytes[1] | bytes[2] << 8 | bytes[3] << 16 | bytes[4] << 24;
    final generator = HydratedGenerator(bytes[0], seed);
    return String.fromCharCodes([for (final byte in bytes.skip(5)) byte ^ generator.next()]);
  }

  /// An address as the page writes it: hex, an address whose first path piece is hex, or plain.
  static String? address(String raw) {
    final value = raw.trim();
    if (RegExp(r'^[0-9a-fA-F]{12,}$').hasMatch(value)) return decode(value);
    final url = Uri.tryParse(value);
    if (url != null && url.host.isNotEmpty) {
      final m = VideoMarkup.matches(r'^/([0-9a-fA-F]{12,})([/,].*)$', url.path).firstOrNull;
      final inner = m == null ? null : decode(m[1]);
      if (m != null && inner != null) {
        final rest = m[2] + (url.hasQuery ? '?${url.query}' : '');
        return '${url.scheme.isEmpty ? 'https' : url.scheme}://${url.host}/$inner$rest';
      }
    }
    return value.isEmpty ? null : value;
  }
}

/// One of the seven number generators, in 32-bit arithmetic that wraps.
class HydratedGenerator {
  HydratedGenerator(this.kind, int seed) : state = seed & _mask;
  final int kind;
  int state;

  static const _mask = 0xFFFFFFFF;
  static int _mul(int a, int b) => (a * b) & _mask;
  static int _add(int a, int b) => (a + b) & _mask;
  static int _shl(int a, int bits) => (a << bits) & _mask;

  /// The next byte to XOR with.
  int next() {
    int out;
    switch (kind) {
      case 1:
        state = _add(_mul(state, 1664525), 1013904223);
        out = state;
      case 2:
        var x = state;
        x ^= _shl(x, 13);
        x ^= x >> 17;
        x ^= _shl(x, 5);
        state = x;
        out = x;
      case 3:
        state = _add(state, 0x9e3779b9);
        var x = state;
        x ^= x >> 16;
        x = _mul(x, 0x85ebca77);
        x ^= x >> 13;
        x = _mul(x, 0xc2b2ae3d);
        x ^= x >> 16;
        out = x;
      case 4:
        state = _add(state, 0x6d2b79f5);
        var x = _shl(state, 7) | (state >> 25);
        x = _add(x, 0x9e3779b9);
        x ^= x >> 11;
        out = _mul(x, 0x27d4eb2d);
      case 5:
        var x = state;
        x ^= _shl(x, 7);
        x ^= x >> 9;
        x ^= _shl(x, 8);
        state = _add(x, 0xa5a5a5a5);
        out = state;
      case 6:
        state = _add(_mul(state, 0x2c9277b5), 0xac564b05);
        final mixed = state ^ (state >> 18);
        out = mixed >> ((state >> 27) & 31);
      default:
        state = _add(state, 0x9e3779b9);
        var e = state ^ _shl(state, 5);
        e = _mul(e, 0x7feb352d);
        e ^= e >> 15;
        out = _mul(e, 0x846ca68b);
    }
    return out & 0xFF;
  }
}
