import 'dart:convert';

import 'video_markup.dart';
import 'video_models.dart';
import 'video_sources.dart';

/// Reads the scripted kind of video website (`ScriptedParser.swift`): a page whose player is set up by a
/// row of script calls (`…setVideoHLS('…')`), lists of `thumb-block` cards with an encoded id
/// (`data-eid`), and people's lists answered as JSON.
class ScriptedParser {
  const ScriptedParser({required this.base});

  /// The website's home address, "https://host".
  final String base;

  static final _engine = VideoEngine.scripted.name;

  // MARK: Addresses

  /// The address of a list. [page] is 1-based; the website counts its pages from 0.
  String feedURL(VideoFeedRequest request, int page) {
    final index = page - 1 < 0 ? 0 : page - 1;
    switch (request.scope) {
      case VideoHomeScope() || VideoBrowseScope():
        return index == 0 ? base : VideoMarkup.address(base, '/new/$index');
      case VideoCategoryScope(:final category):
        final path = '/c/${VideoMarkup.escaped(category.id, path: true)}';
        return VideoMarkup.address(base, index == 0 ? path : '$path/$index');
      case VideoSearchScope(:final text):
        final query = <(String, String)>[('k', text.trim())];
        const sorts = {VideoSort.newest: 'uploaddate', VideoSort.topRated: 'rating', VideoSort.longest: 'length', VideoSort.mostViewed: 'views'};
        if (sorts[request.sort] case final sort?) query.add(('sort', sort));
        const periods = {VideoPeriod.day: 'today', VideoPeriod.week: 'week', VideoPeriod.month: 'month'};
        if (periods[request.period] case final period?) query.add(('datef', period));
        const lengths = {VideoLength.short: '3-10min', VideoLength.medium: '10-20min', VideoLength.long: '20min_more'};
        if (lengths[request.length] case final length?) query.add(('durf', length));
        if (request.hdOnly) query.add(('quality', 'hd'));
        if (index > 0) query.add(('p', '$index'));
        return VideoMarkup.address(base, '/', query);
      case VideoPersonScope(:final person):
        final order = request.sort == VideoSort.newest ? 'new' : 'best';
        return VideoMarkup.address(base, '/${_segment(person.kind)}/${VideoMarkup.escaped(person.slug, path: true)}/videos/$order/$index');
    }
  }

  String videoURL(String key) => VideoMarkup.address(base, '/video.${VideoMarkup.escaped(key, path: true)}/_');
  String suggestionsURL(String text) => VideoMarkup.address(base, '/search-suggest/${VideoMarkup.escaped(text, path: true)}');
  String profileURL(VideoPerson person) => VideoMarkup.address(base, '/${_segment(person.kind)}/${VideoMarkup.escaped(person.slug, path: true)}');

  // MARK: Lists

  /// The cards of a listing, search or category page.
  VideoPage page(String html) {
    final items = cards(html);
    if (items.isEmpty && !_looksLikeSite(html)) throw VideoError.unreadable;
    final hasMore = items.isNotEmpty && RegExp(r'class="[^"]*\bnext-page\b').hasMatch(html);
    return VideoPage(items: items, hasMore: hasMore);
  }

  /// A person's videos, answered as JSON: `{nb_videos, nb_per_page, current_page, videos: [...]}`.
  VideoPage personPage(List<int> json, VideoPerson person) {
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(json, allowMalformed: true));
    } on FormatException {
      throw VideoError.unreadable;
    }
    if (decoded is! Map) throw VideoError.unreadable;
    final rows = [
      for (final row in decoded['videos'] is List ? decoded['videos'] as List : const [])
        if (row is Map) row.cast<String, Object?>(),
    ];
    final items = _unique([
      for (final row in rows)
        if (_row(row) case final item?) item..uploader ??= person,
    ]);
    final total = VideoMarkup.integer(decoded['nb_videos']);
    final perPage = VideoMarkup.integer(decoded['nb_per_page']) ?? 36;
    final current = VideoMarkup.integer(decoded['current_page']) ?? 0;
    final hasMore = items.isNotEmpty && (total != null ? (current + 1) * perPage < total : rows.length >= perPage);
    return VideoPage(items: items, hasMore: hasMore, total: total);
  }

  List<VideoItem> cards(String html) {
    final blocks = VideoMarkup.pieces(html, opening: r'<div\b[^>]*class="[^"]*\bthumb-block\b[^"]*"[^>]*>');
    return _unique([for (final block in blocks) ?_card(block.tag, block.body)]);
  }

  VideoItem? _card(String tag, String body) {
    final attrs = VideoMarkup.attributes(tag);
    final eid = attrs['data-eid'];
    final key = (eid != null && eid.isNotEmpty) ? eid : VideoMarkup.first(r'href="/video\.?([0-9a-z]+)/', body);
    if (key == null) return null;
    final titleLink = VideoMarkup.first(r'<p\b[^>]*class="title"[^>]*>\s*<a\b([^>]*)>', body);
    var title = titleLink == null ? '' : VideoMarkup.attributes(titleLink)['title'] ?? '';
    if (title.isEmpty) {
      final text = VideoMarkup.first(r'<p\b[^>]*class="title"[^>]*>(.*?)</p>', body);
      title = text == null ? '' : VideoMarkup.plainText(text);
    }
    if (title.isEmpty) return null;
    final item = VideoItem(site: _engine, key: key, title: title);
    final imageTag = VideoMarkup.first(r'<img\b([^>]*)>', body);
    if (imageTag != null) {
      final image = VideoMarkup.attributes(imageTag);
      // A card that rotates its picture writes "THUMBNUM" in its address; its fixed picture is beside it.
      final picture = [
        image['data-sfwthumb'],
        image['data-src'],
        image['src'],
      ].whereType<String>().where((url) => !url.contains('THUMBNUM') && !url.contains('lightbox-blank')).firstOrNull;
      item.thumbnailURL = VideoMarkup.link(picture ?? image['data-src']?.replaceAll('THUMBNUM', '1'), base);
      item.previewURL = VideoMarkup.clip(image['data-pvv'], base);
    }
    final metadata = VideoMarkup.first(r'<p\b[^>]*class="metadata"[^>]*>(.*?)</p>', body) ?? '';
    final duration = VideoMarkup.first(r'<span\b[^>]*class="duration"[^>]*>([^<]*)', body);
    item.duration = duration == null ? 0 : minutes(duration);
    item.isHD = body.contains('video-hd-mark');
    final views = VideoMarkup.first(r'([0-9][0-9.,]*[KMBkmb]?)\s*<span\b[^>]*class="sprfluous"[^>]*>\s*Views', metadata);
    if (views != null) item.views = VideoFormat.count(views);
    final added = VideoMarkup.first(r'<span\b[^>]*class="text-disabled"[^>]*>(.*?)</span>\s*(?:<span|$)', metadata);
    if (added != null) {
      final text = VideoMarkup.plainText(added).replaceAll(RegExp(r'^[ -]+|[ -]+$'), '');
      if (text.isNotEmpty) item.added = text;
    }
    final m = VideoMarkup.matches(r'<a\b[^>]*href="(/[^"]+)"[^>]*>\s*<span\b[^>]*class="name"[^>]*>(.*?)</span>', metadata).firstOrNull;
    if (m != null) {
      final person = _person(m[1], VideoMarkup.plainText(m[2]), channel: attrs['data-is-channel'] == '1');
      if (person != null) item.uploader = person;
    }
    return item;
  }

  /// A video in the website's JSON lists (related videos, people's lists).
  VideoItem? _row(Map<String, Object?> row) {
    final key = VideoMarkup.string(row['eid']);
    if (key == null) return null;
    final title = VideoMarkup.decode(VideoMarkup.string(row['tf']) ?? VideoMarkup.string(row['t']) ?? '');
    if (title.isEmpty) return null;
    final item = VideoItem(site: _engine, key: key, title: title);
    final pictures = [row['il'], row['i'], row['if'], row['st1']].map(VideoMarkup.string).whereType<String>().where((url) => !url.contains('THUMBNUM'));
    item.thumbnailURL = VideoMarkup.link(pictures.firstOrNull, base);
    item.previewURL = VideoMarkup.clip(VideoMarkup.string(row['ipu']), base);
    final duration = VideoMarkup.string(row['d']);
    item.duration = duration == null ? 0 : minutes(duration);
    final views = VideoMarkup.string(row['n']);
    item.views = views == null ? null : VideoFormat.count(views);
    final rating = VideoMarkup.string(row['r']);
    item.rating = rating == null ? null : int.tryParse(rating.replaceAll('%', ''));
    item.isHD = VideoMarkup.flag(row['hp']) || VideoMarkup.flag(row['hm']);
    final path = VideoMarkup.string(row['pu']), name = VideoMarkup.string(row['pn']);
    if (path != null && name != null) item.uploader = _person(path, VideoMarkup.decode(name), channel: VideoMarkup.flag(row['ch']));
    return item;
  }

  // MARK: One video

  VideoDetail detail(String html, String key) {
    if (html.contains('class="inlineError"') || html.contains('This video has been deleted')) throw VideoError.removed;
    final calls = <String, String>{};
    for (final m in VideoMarkup.matches(r'''html5player\.set([A-Za-z0-9]+)\(\s*(['"])(.*?)\2\s*\)''', html)) {
      calls.putIfAbsent(m[1], () => m[3]);
    }
    final detail = VideoDetail(
      item: VideoItem(site: _engine, key: key, title: ''),
    );
    final hls = VideoMarkup.link(calls['VideoHLS'], base);
    if (hls != null) detail.streams.add(VideoStream(kind: VideoStreamKind.hls, height: 0, width: 0, url: hls));
    final high = VideoMarkup.link(calls['VideoUrlHigh'], base);
    if (high != null) detail.streams.add(VideoStream(kind: VideoStreamKind.mp4, height: _height(high) ?? 360, width: 0, url: high));
    final low = VideoMarkup.link(calls['VideoUrlLow'], base);
    if (low != null) detail.streams.add(VideoStream(kind: VideoStreamKind.mp4, height: _height(low) ?? 240, width: 0, url: low));
    if (detail.streams.isEmpty) {
      if (html.contains('html5player') || html.contains('thumb-block')) throw VideoError.removed;
      throw VideoError.unreadable;
    }

    final schemaValue = VideoMarkup.json(r'<script\b[^>]*type="application/ld\+json"[^>]*>', html);
    final schema = schemaValue is Map ? schemaValue.cast<String, Object?>() : const <String, Object?>{};
    final item = detail.item;
    final calledTitle = calls['VideoTitle'];
    final schemaName = VideoMarkup.string(schema['name']);
    final ogTitle = VideoMarkup.first(r'<meta\b[^>]*property="og:title"[^>]*content="([^"]*)"', html);
    item.title = calledTitle != null
        ? _unescape(calledTitle)
        : schemaName != null
        ? VideoMarkup.decode(schemaName)
        : ogTitle != null
        ? VideoMarkup.decode(ogTitle)
        : '';
    final thumbnails = schema['thumbnailUrl'];
    item.thumbnailURL = VideoMarkup.link(
      calls['ThumbUrl169'] ?? (thumbnails is List ? VideoMarkup.string(thumbnails.firstOrNull) : null) ?? calls['ThumbUrl'],
      base,
    );
    final ogDuration = VideoMarkup.first(r'<meta\b[^>]*property="og:duration"[^>]*content="([0-9]+)"', html);
    final schemaDuration = VideoMarkup.string(schema['duration']);
    item.duration = int.tryParse(ogDuration ?? '') ?? (schemaDuration == null ? null : VideoMarkup.isoDuration(schemaDuration)) ?? 0;
    final marks = VideoMarkup.first(r'<h2\b[^>]*class="page-title"[^>]*>(.*?)</h2>', html) ?? '';
    item.isHD = marks.contains('video-hd-mark');
    final shownViews = VideoMarkup.first(r'<div\b[^>]*id="v-views"[^>]*>.*?<strong\b[^>]*class="mobile-hide"[^>]*>([^<]*)', html);
    final statistic = schema['interactionStatistic'];
    item.views =
        (shownViews == null ? null : VideoFormat.count(shownViews)) ?? (statistic is Map ? VideoMarkup.integer(statistic['userInteractionCount']) : null);
    final good = VideoMarkup.first(r'<span\b[^>]*class="rating-good-nbr"[^>]*>([^<]*)', html);
    final bad = VideoMarkup.first(r'<span\b[^>]*class="rating-bad-nbr"[^>]*>([^<]*)', html);
    detail.likes = good == null ? null : VideoFormat.count(good);
    detail.dislikes = bad == null ? null : VideoFormat.count(bad);
    final likes = detail.likes, dislikes = detail.dislikes;
    if (likes != null && dislikes != null && likes + dislikes > 0) item.rating = (likes * 100 / (likes + dislikes)).round();
    final uploaded = VideoMarkup.string(schema['uploadDate']);
    detail.uploaded = uploaded == null ? null : VideoMarkup.date(uploaded);
    if (detail.uploaded case final date?) item.added = VideoMarkup.ago(date);

    final tagsList = VideoMarkup.block(html, opening: r'<div\b[^>]*class="[^"]*\bvideo-metadata\b[^"]*"[^>]*>', until: const ['</ul>'], limit: 30000) ?? '';
    final uploader = VideoMarkup.matches(r'<li\b[^>]*class="main-uploader"[^>]*>\s*<a\b([^>]*)>(.*?)</a>', tagsList).firstOrNull;
    if (uploader != null) {
      final link = VideoMarkup.attributes(uploader[1]);
      final shown = VideoMarkup.first(r'<span\b[^>]*class="name"[^>]*>(.*?)</span>', uploader[2]);
      final person = _person(link['href'], shown == null ? '' : VideoMarkup.plainText(shown), channel: uploader[2].contains('icf-device-tv'));
      if (person != null) {
        person.subscribers = VideoMarkup.first(r'<span\b[^>]*class="count"[^>]*>([^<]*)', uploader[2]);
        item.uploader = person;
      }
    } else if (calls['UploaderName'] case final name? when name.isNotEmpty) {
      item.uploader = VideoPerson(kind: VideoPersonKind.user, slug: name, name: name);
    }
    for (final m in VideoMarkup.matches(r'<a\b([^>]*\bis-pornstar\b[^>]*)>(.*?)</a>', tagsList)) {
      final shown = VideoMarkup.first(r'<span\b[^>]*class="name"[^>]*>(.*?)</span>', m[2]);
      final person = _person(VideoMarkup.attributes(m[1])['href'], shown == null ? '' : VideoMarkup.plainText(shown), channel: false);
      if (person != null && !detail.performers.any((other) => other.id == person.id)) detail.performers.add(person);
    }
    for (final m in VideoMarkup.matches(r'<a\b([^>]*\bis-keyword\b[^>]*)>(.*?)</a>', tagsList)) {
      final tag = VideoMarkup.plainText(m[2]);
      if (tag.isNotEmpty && !detail.tags.contains(tag)) detail.tags.add(tag);
    }
    final related = VideoMarkup.json(r'\bvar\s+video_related\s*=', html);
    if (related is List) {
      detail.related = _unique([
        for (final row in related)
          if (row is Map) ?_row(row.cast<String, Object?>()),
      ]).where((item) => item.key != key).toList();
    }
    return detail;
  }

  /// The categories the website lists in its menu.
  List<VideoCategory> categories(String html) {
    final seen = <String>{};
    final result = <VideoCategory>[];
    for (final m in VideoMarkup.matches(r'<a\b[^>]*href="/c/([^"/?#]+)"[^>]*>(.*?)</a>', html)) {
      final id = _percentDecoded(m[1]);
      final name = VideoMarkup.plainText(m[2]);
      if (name.isEmpty || !seen.add(id.toLowerCase())) continue;
      result.add(VideoCategory(id: id, name: name));
    }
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
    if (decoded is! Map) throw VideoError.unreadable;
    final data = decoded['data'] is Map ? decoded['data'] as Map : decoded;
    final words = [
      for (final row in data['keywords'] is List ? data['keywords'] as List : const [])
        if (row is Map) ?VideoMarkup.string(row['N']),
    ];
    return VideoSuggestions(queries: words.take(10).toList());
  }

  /// A person's page top: picture and counts.
  VideoPerson profile(String html, VideoPerson original) {
    final person = original.copy();
    final box = VideoMarkup.block(html, opening: r'<div\b[^>]*class="profile-pic"[^>]*>', until: const ['</picture>', '</div>']);
    if (box != null) {
      final picture = VideoMarkup.first(r'<img\b[^>]*\bsrc="([^"]+)"', box) ?? VideoMarkup.first(r'srcset="([^"\s]+\.jpg[^"\s]*)', box);
      person.avatarURL = VideoMarkup.link(picture, base) ?? person.avatarURL;
    }
    final count = VideoMarkup.first(r'id="pinfo-subscribers"[^>]*>.*?<span>([^<]*)</span>', html);
    if (count != null) {
      final number = VideoFormat.count(count);
      person.subscribers = number == null ? count : VideoMarkup.short(number);
    }
    final shown = VideoMarkup.first(r'<h2\b[^>]*>\s*<strong\b[^>]*class="text-danger"[^>]*>(.*?)</strong>', html);
    if (shown != null) {
      final name = VideoMarkup.plainText(shown);
      if (name.isNotEmpty) person.name = name;
    }
    return person;
  }

  // MARK: The signed-in account

  String get signInURL => VideoMarkup.address(base, '/account');
  String get playlistsURL => VideoMarkup.address(base, '/account/playlists');
  String get favoriteActivityURL => VideoMarkup.address(base, '/account/activities/favorite');
  String subscriptionsURL(int page) => VideoMarkup.address(base, '/account/subscriptions/${page - 1 < 0 ? 0 : page - 1}');

  /// The account's favorite lists, from its playlists page (links to `/favorite/<id>/<name>`).
  List<VideoFavoriteList> favoriteLists(String html) {
    final seen = <String>{};
    final lists = <VideoFavoriteList>[];
    for (final m in VideoMarkup.matches(r'<a\b[^>]*href="(?:https?://[^"/]+)?/favorite/([0-9]+)(?:/([^"/?#]*))?[^"]*"[^>]*>(.*?)</a>', html)) {
      if (!seen.add(m[1])) continue;
      final shown = VideoMarkup.plainText(m[3]);
      final name = shown.isEmpty || shown.length > 80 ? _percentDecoded(m[2]).replaceAll('_', ' ') : shown;
      lists.add(VideoFavoriteList(id: m[1], name: name.isEmpty ? m[1] : name, path: '/favorite/${m[1]}/${m[2].isEmpty ? '_' : m[2]}'));
    }
    return lists;
  }

  /// One page of a favorite list ([page] 1-based; the website counts from 0).
  String favoritesURL(VideoFavoriteList list, int page) => VideoMarkup.address(base, page > 1 ? '${list.path}/${page - 1}' : list.path);

  /// Everyone a subscriptions page links to, each once.
  List<VideoPerson> subscriptions(String html) {
    final seen = <String>{};
    final people = <VideoPerson>[];
    for (final m in VideoMarkup.matches(r'<a\b[^>]*href="(?:https?://[^"/]+)?/(pornstars|models|channels|profiles)/([^"/?#]+)"[^>]*>(.*?)</a>', html)) {
      final person = _person('/${m[1]}/${m[2]}', VideoMarkup.plainText(m[3]), channel: false);
      if (person == null || !seen.add(person.id)) continue;
      people.add(person);
    }
    return people;
  }

  bool isSignedOut(String html) => RegExp(r'signin-form\[password\]').hasMatch(html) && !html.contains('/account/signout');

  // MARK: Small readers

  static String _segment(VideoPersonKind kind) => switch (kind) {
    VideoPersonKind.pornstar => 'pornstars',
    VideoPersonKind.model => 'models',
    VideoPersonKind.channel => 'channels',
    VideoPersonKind.user => 'profiles',
  };

  static const _reserved = {'c', 'tags', 'video', 'new', 'best', 'account', 'lang', 'history', 'watch-later', 'favorite', 'search-suggest'};

  /// "/pornstars/name", "/channels/name", "/profiles/name", or a bare "/name" (an uploader's own page).
  VideoPerson? _person(String? href, String name, {required bool channel}) {
    if (href == null) return null;
    final m = VideoMarkup.matches(r'^(?:https?://[^/]+)?/(?:(pornstars|models|channels|profiles|amateurs)/)?([A-Za-z0-9_.-]+)/?$', href).firstOrNull;
    if (m == null) return null;
    if (_reserved.contains(m[2].toLowerCase())) return null;
    if (m[2].startsWith('video') && m[1].isEmpty) return null;
    final kind = switch (m[1].toLowerCase()) {
      'pornstars' => VideoPersonKind.pornstar,
      'models' || 'amateurs' => VideoPersonKind.model,
      'channels' => VideoPersonKind.channel,
      'profiles' => VideoPersonKind.user,
      _ => channel ? VideoPersonKind.channel : VideoPersonKind.user,
    };
    return VideoPerson(kind: kind, slug: m[2], name: name.isEmpty ? m[2] : name);
  }

  /// "10 min" → 600; "1 h 5 min" → 3900; "45 sec" → 45; "12:34" → 754.
  static int minutes(String raw) {
    final text = VideoMarkup.plainText(raw).toLowerCase();
    if (text.contains(':')) return VideoFormat.seconds(text);
    var total = 0;
    for (final m in VideoMarkup.matches(r'([0-9]+)\s*(h|min|sec|s)\b', text)) {
      final value = int.tryParse(m[1]) ?? 0;
      total += switch (m[2]) {
        'h' => value * 3600,
        'min' => value * 60,
        _ => value,
      };
    }
    return total;
  }

  static int? _height(String url) => int.tryParse(VideoMarkup.first(r'_([0-9]{3,4})p\.mp4', Uri.tryParse(url)?.path ?? url) ?? '');

  /// The text of a script call's quoted argument: `\'` and `\\` back to themselves.
  static String _unescape(String text) => VideoMarkup.decode(text.replaceAll(r"\'", "'").replaceAll(r'\"', '"').replaceAll(r'\\', r'\'));

  static String _percentDecoded(String text) {
    try {
      return Uri.decodeComponent(text);
    } on Object {
      return text;
    }
  }

  bool _looksLikeSite(String html) =>
      html.contains('html5player') || html.contains('class="mozaique') || html.contains('id="content"') || html.contains('xv.conf');

  static List<VideoItem> _unique(List<VideoItem> items) {
    final seen = <String>{};
    return items.where((item) => seen.add(item.key)).toList();
  }

  // MARK: Recognizing

  /// Marks of this kind of website's pages.
  static bool isPage(String html) {
    const marks = ['html5player.setVideo', 'thumb-block', 'data-eid=', 'class="mozaique', 'xv.conf', 'xv.thumbs'];
    return marks.where(html.contains).length >= 2;
  }
}
