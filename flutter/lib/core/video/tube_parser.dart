import 'dart:convert';
import 'dart:math' as math;

import 'video_models.dart';

/// Reads a tube website's pages and answers into the app's video models, and writes the addresses to ask for.
/// Only inert text is taken out; no remote markup or JavaScript is run. The one script that is "followed"
/// is the arithmetic of the website's are-you-a-browser page, worked out here by hand.
///
/// Ported from `TubeParser.swift` line for line: the same patterns, read case-insensitively with `.`
/// crossing lines, as `NSRegularExpression` reads them there.
abstract final class TubeParser {
  /// The connected website's home address, set when a site is chosen. No address is built in.
  static String base = 'https://video.invalid';

  /// What the website's pages and cookies share: its address without "www.".
  static String get domain => VideoSite.domainOf(base);

  static bool isOwn(String? host) {
    var name = (host ?? '').toLowerCase();
    while (name.startsWith('.')) {
      name = name.substring(1);
    }
    while (name.endsWith('.')) {
      name = name.substring(0, name.length - 1);
    }
    final own = domain;
    if (name.isEmpty || own.isEmpty) return false;
    return name == own || name.endsWith('.$own');
  }

  /// What the media hosts want to be told about who is asking.
  static Map<String, String> get playbackHeaders {
    var origin = base;
    while (origin.endsWith('/')) {
      origin = origin.substring(0, origin.length - 1);
    }
    return {'Referer': '$origin/', 'Origin': origin};
  }

  // MARK: Addresses

  /// The address of a list. [page] is 1-based.
  /// Whether a list is the website's own main feed: its front page, or browsing in its default order
  /// with no filters, which is what the front page continues into.
  static bool isFrontPage(VideoFeedRequest request) => switch (request.scope) {
    VideoHomeScope() => true,
    VideoBrowseScope() =>
      request.sort == VideoSort.featured && request.length == VideoLength.any && request.production == VideoProduction.any && !request.hdOnly,
    _ => false,
  };

  static String feedURL(VideoFeedRequest request, int page) {
    // The front page is one mixed page (hot and most viewed where the visitor is, recently featured,
    // channels); its own "more" link goes on to the featured list's page 2, and so does the app.
    if (isFrontPage(request)) return page > 1 ? _address('/video', [('page', '$page')]) : base;
    var path = '/video';
    final query = <(String, String)>[];
    // Sort names differ by the kind of list: search calls newest "mr", browsing calls it "cm", and
    // channels have their own two. A sort a list does not offer is left out, which gives its default order.
    var sorts = <VideoSort, String>{VideoSort.hot: 'ht', VideoSort.mostViewed: 'mv', VideoSort.topRated: 'tr', VideoSort.newest: 'cm', VideoSort.longest: 'lg'};
    var filtered = true;
    switch (request.scope) {
      case VideoHomeScope() || VideoBrowseScope():
        break;
      case VideoCategoryScope(:final category):
        if (category.id.isNotEmpty && RegExp(r'^[0-9]+$').hasMatch(category.id)) {
          query.add(('c', category.id));
        } else {
          path = '/categories/${_escaped(category.id, path: true)}';
        }
      case VideoSearchScope(:final text):
        path = '/video/search';
        query.add(('search', text.trim()));
        sorts = {VideoSort.mostViewed: 'mv', VideoSort.topRated: 'tr', VideoSort.newest: 'mr', VideoSort.longest: 'lg'};
      case VideoPersonScope(:final person):
        path = '/${_segment(person.kind)}/${_escaped(person.slug, path: true)}/videos';
        // A person's page opens on the newest videos, so newest needs no name.
        sorts = person.kind == VideoPersonKind.channel
            ? {VideoSort.mostViewed: 'vi', VideoSort.topRated: 'ra'}
            : {VideoSort.mostViewed: 'mv', VideoSort.topRated: 'tr', VideoSort.longest: 'lg'};
        filtered = false;
    }
    if (filtered && request.production != VideoProduction.any) query.add(('p', request.production.name));
    if (sorts[request.sort] case final sort?) query.add(('o', sort));
    if (filtered) {
      if (request.sort == VideoSort.mostViewed || request.sort == VideoSort.topRated) {
        query.add((
          't',
          switch (request.period) {
            VideoPeriod.day => 't',
            VideoPeriod.week => 'w',
            VideoPeriod.month => 'm',
            VideoPeriod.year => 'y',
            VideoPeriod.all => 'a',
          },
        ));
      }
      switch (request.length) {
        case VideoLength.any:
          break;
        case VideoLength.short:
          query.add(('max_duration', '10'));
        case VideoLength.medium:
          query.add(('min_duration', '10'));
          query.add(('max_duration', '30'));
        case VideoLength.long:
          query.add(('min_duration', '30'));
      }
      if (request.hdOnly) query.add(('hd', '1'));
    }
    if (page > 1) query.add(('page', '$page'));
    return _address(path, query);
  }

  static String videoURL(String key) => _address('/view_video.php', [('viewkey', key)]);

  static String suggestionsURL(String text, String token) =>
      _address('/api/v1/video/search_autocomplete', [('pornstars', 'true'), ('token', token), ('orientation', 'straight'), ('q', text), ('alt', '0')]);

  static String get categoriesURL => _address('/categories', const []);

  // MARK: Lists

  /// The videos of a listing, search, front or profile page.
  static VideoPage page(String html, VideoScope scope) {
    if (isChallenge(html)) throw VideoError.blocked;
    // Every page also carries small video lists in its header menus and side strips; only the page's
    // own list counts. Search never falls back to "any list", because a search with no results shows
    // suggestions that must not pass for results.
    final List<String> names;
    var fallback = true;
    switch (scope) {
      case VideoHomeScope():
        names = ['singleFeedSection'];
      case VideoBrowseScope() || VideoCategoryScope():
        names = ['videoCategory'];
      case VideoSearchScope():
        names = ['videoSearchResult'];
        fallback = false;
      case VideoPersonScope():
        names = ['mostRecentVideosSection', 'showAllChanelVideos', 'moreData', 'videoCategory'];
    }
    ({int start, String inner})? found;
    for (final name in names) {
      final list = _list(html, name);
      if (list != null) {
        found = list;
        break;
      }
    }
    List<VideoItem> items;
    if (found != null) {
      items = _cards(found.inner);
    } else if (fallback) {
      items = _unique([for (final list in _namedLists(html)) ..._cards(list)]);
    } else {
      items = [];
    }
    if (items.isEmpty && found == null && !_looksLikeSite(html)) throw VideoError.unreadable;
    if (scope case VideoPersonScope(:final person)) {
      // A channel's own list does not repeat the channel under each video.
      for (final item in items) {
        item.uploader ??= person;
      }
    }
    var hasMore = false;
    if (scope is VideoHomeScope) {
      // The front page's only way on is its link to the featured list's second page.
      hasMore = items.isNotEmpty && html.contains('/video?page=2');
    } else {
      hasMore =
          items.isNotEmpty &&
          _matches(r'<li\b[^>]*class="([^"]*\bpage_next\b[^"]*)"[^>]*>\s*<a\b([^>]*)>', html).any((m) {
            final href = _attributes(m[2])['href'] ?? '';
            return !m[1].contains('disabled') && href.isNotEmpty && !href.startsWith('javascript');
          });
    }
    var total = int.tryParse(_first(r'VIDEOS_FILTER\s*=\s*\{[^\n]*?"resultsCount"\s*:\s*"?([0-9]+)', html) ?? '');
    if (total == null && found != null) {
      // Profile pages write "Showing 1-40 of 775" above the list instead.
      final before = _suffix(html.substring(0, found.start), 8000);
      final showing = _matches(r'class="showingInfo"[^>]*>(.*?)</div>', before).lastOrNull;
      final text = showing == null ? null : _first(r'\bof\s+([0-9][0-9,]*)', _plainText(showing[1]));
      total = text == null ? null : VideoFormat.count(text);
    }
    return VideoPage(items: _unique(items), hasMore: hasMore, total: total);
  }

  // MARK: One video

  /// Everything the video's own page tells, with the related videos listed on that page.
  static VideoDetail detail(String html, String key) {
    if (isChallenge(html)) throw VideoError.blocked;
    final found = _flashvars(html);
    if (_flag(found?['video_unavailable_country']) ||
        html.contains('geoBlocked') ||
        html.contains('unavailable in your country') ||
        html.contains('Unavailable in your country')) {
      throw VideoError.regionBlocked;
    }

    final detail = VideoDetail(
      item: VideoItem(key: key, title: ''),
    );
    final definitions = found?['mediaDefinitions'];
    for (final entry in definitions is List ? definitions.whereType<Map<String, Object?>>() : const <Map<String, Object?>>[]) {
      final text = entry['videoUrl'];
      if (text is! String || text.isEmpty || !_isURL(text)) continue;
      final format = entry['format'] is String ? (entry['format']! as String).toLowerCase() : '';
      if (format == 'hls') {
        detail.streams.add(VideoStream(kind: VideoStreamKind.hls, height: _height(entry), width: _int(entry['width']) ?? 0, url: text));
      } else if (format == 'mp4') {
        // The mp4 entry is usually not a file but an address that answers with the list of files.
        if (_flag(entry['remote']) || Uri.parse(text).path.endsWith('get_media')) {
          detail.filesURL = text;
        } else {
          detail.streams.add(VideoStream(kind: VideoStreamKind.mp4, height: _height(entry), width: _int(entry['width']) ?? 0, url: text));
        }
      }
    }
    detail.streams.sort((a, b) {
      final ka = a.kind == VideoStreamKind.hls ? 1 : 0, kb = b.kind == VideoStreamKind.hls ? 1 : 0;
      return ka != kb ? kb.compareTo(ka) : b.height.compareTo(a.height);
    });

    if (detail.streams.isEmpty && detail.filesURL == null) {
      // Nothing to play: the page says why in one of several ways, depending on its age and layout.
      if (_flag(found?['video_unavailable']) ||
          _matches(r'<(?:div|section)\b[^>]*class="[^"]*\b(?:removed|noVideo)\b', html).isNotEmpty ||
          html.contains('This video has been disabled') ||
          html.contains('has been removed') ||
          html.contains('Page Not Found')) {
        throw VideoError.removed;
      }
      if (html.contains('id="lockedPlayer"') ||
          RegExp('Upgrade to [A-Za-z]+ Premium').hasMatch(html) ||
          _matches(r'VIDEO_SHOW\s*=\s*\{[^\n]*?"isPremium"\s*:\s*(?:1|true)\b', html).isNotEmpty ||
          _matches(r'"saleVideo"\s*:\s*true', html).isNotEmpty) {
        throw VideoError.membersOnly;
      }
      // A page of the website with no player at all is how a video that is gone looks.
      if (found == null && _looksLikeSite(html)) throw VideoError.removed;
      throw VideoError.unreadable;
    }
    if (_flag(found?['video_unavailable'])) throw VideoError.removed;
    final vars = found ?? const <String, Object?>{};

    final likes = int.tryParse(_first(r'"currentUp"\s*:\s*"?([0-9]+)', html) ?? '');
    final dislikes = int.tryParse(_first(r'"currentDown"\s*:\s*"?([0-9]+)', html) ?? '');
    detail.likes = likes;
    detail.dislikes = dislikes;

    final item = VideoItem(key: key, title: vars['video_title'] is String ? _decode(vars['video_title']! as String) : '');
    if (item.title.isEmpty) {
      final heading = _first(r'<h1\b[^>]*class="[^"]*\btitle\b[^"]*"[^>]*>(.*?)</h1>', html);
      item.title = heading == null ? '' : _plainText(heading);
    }
    item.thumbnailURL = vars['image_url'] is String ? _link(vars['image_url']! as String) : null;
    item.duration = _int(vars['video_duration']) ?? 0;
    item.isHD = _flag(vars['isHD']);
    final views = _first(r'<div\b[^>]*class="views"[^>]*>\s*<span\b[^>]*class="count"[^>]*>([^<]*)', html);
    item.views = views == null ? null : VideoFormat.count(views);
    final added = _first(r'<div\b[^>]*class="videoInfo"[^>]*>([^<]*)', html);
    final addedText = added == null ? null : _plainText(added);
    item.added = addedText == null || addedText.isEmpty ? null : addedText;
    if (likes != null && dislikes != null && likes + dislikes > 0) {
      item.rating = (likes * 100 / (likes + dislikes)).round();
    }
    item.uploader = _pageUploader(html);
    detail.item = item;

    detail.isVertical = _flag(vars['isVertical']);
    detail.relatedURL = vars['related_url'] is String ? _link(vars['related_url']! as String) : null;
    final uploaded = _first(r'"uploadDate"\s*:\s*"([^"]+)"', html);
    detail.uploaded = uploaded == null ? null : _date(uploaded);
    detail.storyboard = _storyboard(vars['thumbs']);
    detail.heat = _heat(vars['hotspots']);
    detail.chapters = _chapters(vars['actionTags'] is String ? vars['actionTags']! as String : '');

    if (_block(html, r'<div\b[^>]*class="[^"]*\bpornstarsWrapper\b[^"]*"[^>]*>', ['</div>', '<div']) case final block?) {
      for (final m in _matches(r'<a\b([^>]*)>(.*?)</a>', block)) {
        final attrs = _attributes(m[1]);
        if (attrs['class']?.contains('pstar-list-btn') != true) continue;
        final person = _person(attrs['href'], _plainText(m[2]));
        if (person == null) continue;
        final image = _first(r'<img\b([^>]*)>', m[2]);
        person.avatarURL = image == null ? null : _picture(_attributes(image));
        if (!detail.performers.any((other) => other.id == person.id)) detail.performers.add(person);
      }
    }
    if (_block(html, r'<div\b[^>]*class="categoriesWrapper"[^>]*>', ['</div>']) case final block?) {
      for (final m in _matches(r'<a\b([^>]*)>(.*?)</a>', block)) {
        // Some entries in this row are searches or special pages, not categories; those have no id to list by.
        final id = _categoryID(_attributes(m[1])['href']);
        if (id == null || detail.categories.any((category) => category.id == id)) continue;
        detail.categories.add(VideoCategory(id: id, name: _plainText(m[2])));
      }
    }
    if (_block(html, r'<div\b[^>]*class="tagsWrapper"[^>]*>', ['</div>']) case final block?) {
      for (final m in _matches(r'<a\b([^>]*)>(.*?)</a>', block)) {
        if (_attributes(m[1])['data-label'] != 'tag') continue;
        final tag = _plainText(m[2]);
        if (tag.isNotEmpty && !detail.tags.contains(tag)) detail.tags.add(tag);
      }
    }
    final lists = [
      for (final id in ['relatedVideosListing', 'recommendedVideosListing'])
        if (_list(html, id) case final list?) list.inner,
    ];
    detail.related = _unique([for (final list in lists) ..._cards(list)]).where((other) => other.key != key).toList();
    return detail;
  }

  /// More videos like one: the answer of the address in [VideoDetail.relatedURL].
  static List<VideoItem> related(List<int> json) {
    final groups = _json(json);
    if (groups is! Map<String, Object?>) throw VideoError.unreadable;
    const order = ['related', 'more', 'mostViewed', 'topRated'];
    final names = [...order.where(groups.containsKey), ...(groups.keys.where((name) => !order.contains(name)).toList()..sort())];
    final items = <VideoItem>[];
    for (final name in names) {
      final rows = groups[name];
      if (rows is! List) continue;
      for (final row in rows.whereType<List<Object?>>()) {
        // Each video is a bare list of values whose places are fixed.
        if (row.length <= 4 || row[4] is! String) continue;
        final key = _viewKey(row[4]! as String);
        if (key == null) continue;
        final extra = row.length > 10 && row[10] is Map<String, Object?> ? row[10]! as Map<String, Object?> : const <String, Object?>{};
        final item = VideoItem(key: key, title: _decode(row[1] is String ? row[1]! as String : ''));
        item.thumbnailURL =
            (extra['highResThumb'] is String ? _link(extra['highResThumb']! as String) : null) ?? (row[0] is String ? _link(row[0]! as String) : null);
        item.duration = VideoFormat.seconds(row[2] is String ? row[2]! as String : '');
        item.rating = _int(row[3]);
        if (row.length > 5) item.views = _int(row[5]) ?? (row[5] is String ? VideoFormat.count(row[5]! as String) : null);
        if (row.length > 6) item.previewURL = row[6] is String ? _clip(row[6]! as String) : null;
        if (row.length > 8) {
          final person = _person(row[8] is String ? row[8]! as String : null, _decode(row[7] is String ? row[7]! as String : ''));
          if (person != null) {
            person.verified = _flag(extra['hasCheckmark']);
            item.uploader = person;
          }
        }
        items.add(item);
      }
    }
    return _unique(items);
  }

  /// The plain files of a video, largest first: the answer of the address in [VideoDetail.filesURL].
  static List<VideoStream> files(List<int> json) {
    final rows = _json(json);
    if (rows is! List || rows.any((row) => row is! Map<String, Object?>)) throw VideoError.unreadable;
    final streams = <VideoStream>[];
    for (final row in rows.cast<Map<String, Object?>>()) {
      final text = row['videoUrl'];
      if (text is! String || text.isEmpty || !_isURL(text)) continue;
      final kind = row['format'] is String && (row['format']! as String).toLowerCase() == 'hls' ? VideoStreamKind.hls : VideoStreamKind.mp4;
      streams.add(VideoStream(kind: kind, height: _height(row), width: _int(row['width']) ?? 0, url: text));
    }
    // An answer with rows but no file in any of them is the website's way of saying no (an error list).
    if (streams.isEmpty && rows.isNotEmpty) throw VideoError.unreadable;
    return streams..sort((a, b) => b.height.compareTo(a.height));
  }

  // MARK: Categories, search help

  static List<VideoCategory> categories(String html) {
    if (isChallenge(html)) throw VideoError.blocked;
    final result = <VideoCategory>[];
    final seen = <String>{};
    for (final card in _pieces(html, r'<li\b[^>]*class="[^"]*\bcatPic\b[^"]*"[^>]*>')) {
      final number = _attributes(card.tag)['data-category'];
      final title = _first(r'class="[^"]*\bcategoryTitleWrapper\b[^"]*"[^>]*>(.*?)</span>\s*</a>', card.body) ?? card.body;
      final link = _first(r'<a\b([^>]*)>', title);
      final href = link == null ? null : _attributes(link)['href'];
      final strong = _first(r'<strong\b[^>]*>(.*?)</strong>', title);
      final alt = _first(r'<a\b[^>]*\balt="([^"]*)"', card.body);
      final name = strong != null ? _plainText(strong) : (alt != null ? _decode(alt) : '');
      final id = _categoryID(href) ?? number;
      if (id == null || id.isEmpty || name.isEmpty || !seen.add(id)) continue;
      final category = VideoCategory(id: id, name: name);
      for (final m in _matches(r'<img\b([^>]*)>', card.body)) {
        final picture = _picture(_attributes(m[1]));
        if (picture != null) {
          category.imageURL = picture;
          break;
        }
      }
      final count = _first(r'class="[^"]*\bvideoCount\b[^"]*"[^>]*>.*?<var\b[^>]*>([^<]*)</var>', card.body);
      category.count = count == null ? null : VideoFormat.count(count);
      result.add(category);
    }
    if (result.isEmpty) throw VideoError.unreadable;
    return result;
  }

  /// What the search field offers for a few typed letters. A refused token throws [VideoError.blocked]:
  /// the token and the cookies of the page it came from have to be fetched again.
  static VideoSuggestions suggestions(List<int> json) {
    final object = _json(json);
    if (object is List && object.every((row) => row is Map<String, Object?>)) {
      final errors = object.cast<Map<String, Object?>>();
      if (errors.any((row) => row['field'] == 'token' || (row['message'] is String && (row['message']! as String).toLowerCase().contains('token')))) {
        throw VideoError.blocked;
      }
      throw VideoError.unreadable;
    }
    if (object is! Map<String, Object?>) throw VideoError.unreadable;
    final result = VideoSuggestions();
    final queries = object['queries'];
    for (final text in queries is List ? queries.whereType<String>() : const <String>[]) {
      if (!result.queries.contains(text)) result.queries.add(text);
    }
    for (final (name, kind) in [('pornstars', VideoPersonKind.pornstar), ('models', VideoPersonKind.model), ('channels', VideoPersonKind.channel)]) {
      final rows = object[name];
      for (final row in rows is List ? rows.whereType<Map<String, Object?>>() : const <Map<String, Object?>>[]) {
        final slug = row['slug'];
        if (slug is! String || slug.isEmpty) continue;
        final person = VideoPerson(kind: kind, slug: slug, name: row['name'] is String ? row['name']! as String : slug);
        if (!result.people.any((other) => other.id == person.id)) result.people.add(person);
      }
    }
    return result;
  }

  /// The token the search field of any page carries; suggestions are refused without it.
  static String? searchToken(String html) {
    for (final m in _matches(r'<input\b([^>]*\bid="searchInput"[^>]*)>', html)) {
      final token = _attributes(m[1])['data-token'];
      if (token != null && token.isNotEmpty) return token;
    }
    return null;
  }

  /// What is searched for most right now; every page carries the list for its search field.
  static List<String> trending(String html) {
    for (final m in _matches(r'<search-list\b([^>]*)>', html)) {
      final attrs = _attributes(m[1]);
      final text = attrs['search-list'];
      if (attrs['type'] != 'trending' || text == null) continue;
      final rows = _json(utf8.encode(text));
      if (rows is! List) continue;
      final result = <String>[];
      for (final row in rows.whereType<Map<String, Object?>>()) {
        final value = row['value'] is String ? (row['value']! as String).trim() : '';
        if (value.isEmpty || result.contains(value)) continue;
        result.add(value);
      }
      if (result.isNotEmpty) return result;
    }
    return [];
  }

  /// Fills the picture, counts and the verified mark from the header of a person's page.
  static VideoPerson profile(String html, VideoPerson listed) {
    final person = listed.copy();
    final avatar = _first(r'<img\b([^>]*\bid="getAvatar"[^>]*)>', html);
    final picture = avatar == null ? null : _picture(_attributes(avatar));
    if (picture != null) person.avatarURL = picture;
    // Only the header says who the page is about; the video cards below carry other people's marks.
    final header = _block(html, r'<section\b[^>]*(?:class|id)="(?:topProfileHeader|channelsProfile)"[^>]*>', ['id="mainMenuProfile"', 'id="channelsBody"']);
    if (header != null) {
      if (_matches(r'verified-icon|verifiedIcon|verifiedPornstar', header).isNotEmpty) person.verified = true;
      if (person.name.isEmpty) {
        final heading = _first(r'<h1\b[^>]*>(.*?)</h1>', header);
        final name = heading == null ? '' : _plainText(heading);
        if (name.isNotEmpty) person.name = name;
      }
      final subscribers =
          _first(r'data-title="Subscribers:[^"]*"[^>]*>\s*<span\b[^>]*class="big"[^>]*>([^<]*)', header) ??
          _first(r'([0-9][0-9.,]*[KMB]?)\s*<br\s*/?>\s*<span>\s*SUBSCRIBERS', header);
      if (subscribers != null) person.subscribers = subscribers.trim();
      final videos = _first(r'([0-9][0-9.,]*[KMB]?)\s*<br\s*/?>\s*<span>\s*VIDEOS\s*<', header);
      if (videos != null) person.videoCount = videos;
    }
    if (person.videoCount == null) {
      final found = _list(html, 'mostRecentVideosSection');
      if (found != null) {
        final before = _suffix(html.substring(0, found.start), 8000);
        final showing = _matches(r'class="showingInfo"[^>]*>(.*?)</div>', before).lastOrNull;
        if (showing != null) person.videoCount = _first(r'\bof\s+([0-9][0-9,]*)', _plainText(showing[1]));
      }
    }
    return person;
  }

  // MARK: The signed-in account

  /// The account's name from a link to its own page ("/users/name", with or without the website's address).
  static String? accountNameFromLink(String link) {
    final found = _first(r'''/users/([^/?#"']+)''', link);
    if (found == null) return null;
    final name = _percentDecoded(found);
    return name.isEmpty || name.length > 100 ? null : name;
  }

  /// The account's name from a page read while signed in: the first link to a user's own page in the page's top menu.
  static String? accountName(String html) {
    final head = html.length > 200000 ? html.substring(0, 200000) : html;
    final link = _first(r'href="((?:https?://[^"/]+)?/users/[^"/?#]+)"', head);
    return link == null ? null : accountNameFromLink(link);
  }

  static String favoritesURL(String account, int page) =>
      _address('/users/${_escaped(account, path: true)}/videos/favorites', [if (page > 1) ('page', '$page')]);

  static String subscriptionsURL(String account) => _address('/users/${_escaped(account, path: true)}/subscriptions', const []);

  /// Everyone a subscriptions page links to: performers, models and channels, each once, in page order.
  static List<VideoPerson> subscriptions(String html, String account) {
    final seen = <String>{};
    final people = <VideoPerson>[];
    for (final m in _matches(r'<a\b[^>]*href="(?:https?://[^"/]+)?/(model|pornstar|channels)/([^"/?#]+)"[^>]*>(.*?)</a>', html)) {
      final kind = switch (m[1].toLowerCase()) {
        'model' => VideoPersonKind.model,
        'pornstar' => VideoPersonKind.pornstar,
        _ => VideoPersonKind.channel,
      };
      final slug = m[2];
      if (slug.length > 100 || slug.toLowerCase() == account.toLowerCase() || !seen.add('${kind.name}/${slug.toLowerCase()}')) continue;
      final shown = _plainText(m[3]);
      final name = shown.isEmpty || shown.length > 80
          ? slug.replaceAll('-', ' ').split(' ').map((word) => word.isEmpty ? word : word[0].toUpperCase() + word.substring(1).toLowerCase()).join(' ')
          : shown;
      people.add(VideoPerson(kind: kind, slug: _percentDecoded(slug), name: name));
    }
    return people;
  }

  // MARK: The are-you-a-browser page

  static bool isChallenge(String html) => html.contains('leastFactor') && _matches(r'document\.cookie\s*=\s*"[A-Za-z0-9_]+=', html).isNotEmpty;

  /// The cookie (name, value) a challenge page asks for, or null when the page is not a challenge.
  /// The page's script starts from two numbers, adds or subtracts products depending on the bits of one of
  /// them, and wants the result back split into its smallest factor and the rest.
  static ({String name, String value})? challengeCookie(String html) {
    if (!isChallenge(html)) return null;
    // The script hides decoy numbers inside comments, so those go first.
    final script = html.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
    final name = _first(r'document\.cookie\s*=\s*"([A-Za-z0-9_]+)=', script);
    final token = _first(r'\+\s*s\s*\+\s*":([0-9]+):', script);
    var p = BigInt.tryParse(_first(r'\bvar\s+p\s*=\s*(-?[0-9]+)\s*;', script) ?? '');
    final s = BigInt.tryParse(_first(r'\bvar\s+s\s*=\s*(-?[0-9]+)\s*;', script) ?? '');
    if (name == null || token == null || p == null || s == null) return null;
    const steps =
        r'if\s*\(\s*\(\s*s\s*>>\s*([0-9]+)\s*\)\s*&\s*1\s*\)\s*p\s*\+=\s*([0-9]+)\s*\*\s*([0-9]+)\s*;\s*else\s*p\s*-=\s*([0-9]+)\s*\*\s*([0-9]+)\s*;'
        r'|\bp\s*([+-])=\s*([0-9]+)\s*;';
    for (final m in _matches(steps, script)) {
      final shift = int.tryParse(m[1]), a = BigInt.tryParse(m[2]), b = BigInt.tryParse(m[3]), c = BigInt.tryParse(m[4]), d = BigInt.tryParse(m[5]);
      if (shift != null && a != null && b != null && c != null && d != null) {
        final bit = shift < 63 ? (s >> shift) & BigInt.one : BigInt.zero;
        p = _wrap(bit == BigInt.one ? p! + a * b : p! - c * d);
      } else if (BigInt.tryParse(m[7]) case final amount?) {
        p = _wrap(m[6] == '+' ? p! + amount : p! - amount);
      }
    }
    final n = _leastFactor(p!);
    if (n == BigInt.zero) return null;
    return (name: name, value: '$n*${p ~/ n}:$s:$token:1');
  }

  /// Wraps to 64 bits, as Swift's `&+` and `&*` do.
  static BigInt _wrap(BigInt value) => value.toSigned(64);

  /// The smallest factor above 1, the way the page's own function answers for odd cases
  /// (0 for 0, 1 for ±1, the number itself when it is prime or negative).
  static BigInt _leastFactor(BigInt n) {
    if (n == BigInt.zero) return BigInt.zero;
    if (n == BigInt.one || n == -BigInt.one) return BigInt.one;
    for (final small in [2, 3, 5]) {
      if (n % BigInt.from(small) == BigInt.zero) return BigInt.from(small);
    }
    if (n.isNegative) return n;
    var i = BigInt.from(7);
    while (i <= n ~/ i) {
      if (n % i == BigInt.zero) return i;
      i += BigInt.two;
    }
    return n;
  }

  // MARK: Video cards

  /// The inside of the list with this id, and where it starts in the page.
  static ({int start, String inner})? _list(String html, String id) {
    final opening = _ranges('<ul\\b[^>]*\\bid\\s*=\\s*["\']${RegExp.escape(id)}["\'][^>]*>', html).firstOrNull;
    if (opening == null) return null;
    final close = html.indexOf('</ul>', opening.end);
    final end = close < 0 ? html.length : close;
    return (start: opening.start, inner: html.substring(opening.end, end));
  }

  /// Every named list of the page except the ones that sit on all pages (header menus, the strip under the results).
  /// Lists with no name are carousels and adverts.
  static List<String> _namedLists(String html) {
    const skipped = {'hottestMenuSection', 'recommMenuSection', 'playListHeaderSection', 'bottomVideos', 'headerMainMenu'};
    final result = <String>[];
    for (final opening in _ranges(r'<ul\b[^>]*>', html)) {
      final id = _attributes(opening[0]!)['id'];
      if (id == null || skipped.contains(id)) continue;
      final close = html.indexOf('</ul>', opening.end);
      final inner = html.substring(opening.end, close < 0 ? html.length : close);
      if (inner.contains('pcVideoListItem')) result.add(inner);
    }
    return result;
  }

  static List<VideoItem> _cards(String list) => [
    for (final piece in _pieces(list, r'<li\b[^>]*class="[^"]*\bpcVideoListItem\b[^"]*"[^>]*>'))
      // Adverts sit between the cards as list entries of their own; a card ends where the next entry starts.
      ?_card(piece.tag, _until(piece.body, '<li')),
  ];

  static String _until(String body, String mark) {
    final index = _expression(RegExp.escape(mark)).firstMatch(body)?.start;
    return index == null ? body : body.substring(0, index);
  }

  static VideoItem? _card(String tag, String body) {
    // Paid, private and advert cards look like videos but open nothing a guest can play.
    for (final mark in ['premiumIcon', 'tjListItem', 'sniperModeEngaged', 'privateOverlay', 'phpFreeBlock']) {
      if (tag.contains(mark) || body.contains(mark)) return null;
    }
    final links = [for (final m in _matches(r'<a\b([^>]*)>', body)) _attributes(m[1])];
    final video = links.where((link) => link['href']?.contains('viewkey=') == true).firstOrNull;
    if (video == null && links.any((link) => link['href']?.startsWith('javascript') == true)) return null;
    final vkey = _attributes(tag)['data-video-vkey'];
    final key = vkey != null && vkey.isNotEmpty ? vkey : (video?['href'] == null ? null : _viewKey(video!['href']!));
    if (key == null) return null;
    var title = links.where((link) => link['href']?.contains('viewkey=') == true && (link['title'] ?? '').isNotEmpty).firstOrNull?['title'] ?? '';
    if (title.isEmpty) {
      final span = _first(r'<span\b[^>]*class="[^"]*\btitle\b[^"]*"[^>]*>\s*<a\b[^>]*>(.*?)</a>', body);
      title = span == null ? '' : _plainText(span);
    }
    if (title.isEmpty) return null;
    final item = VideoItem(key: key, title: title.trim());
    final image = _first(r'<img\b([^>]*)>', body);
    if (image != null) {
      final attrs = _attributes(image);
      item.thumbnailURL = _picture(attrs);
      item.previewURL = attrs['data-mediabook'] == null ? null : _clip(attrs['data-mediabook']!);
    }
    final duration = _first(r'<var\b[^>]*class="[^"]*\bduration\b[^"]*"[^>]*>([^<]*)', body);
    item.duration = duration == null ? 0 : VideoFormat.seconds(duration);
    final views = _first(r'<span\b[^>]*class="views"[^>]*>.*?<var\b[^>]*>([^<]*)</var>', body);
    item.views = views == null ? null : VideoFormat.count(views);
    final added = _first(r'<var\b[^>]*class="[^"]*\badded\b[^"]*"[^>]*>([^<]*)', body);
    final addedText = added == null ? null : _plainText(added);
    item.added = addedText == null || addedText.isEmpty ? null : addedText;
    item.isHD = body.contains('hd-thumbnail');
    final wrap = body.indexOf('class="usernameWrap');
    if (wrap >= 0) {
      final rest = body.substring(wrap + 'class="usernameWrap'.length);
      final m = _matches(r'<a\b([^>]*)>(.*?)</a>', rest).firstOrNull;
      final person = m == null ? null : _person(_attributes(m[1])['href'], _plainText(m[2]));
      if (person != null) {
        // The mark sits beside the name; in one layout just outside the name's own box.
        person.verified = rest.substring(0, math.min(700, rest.length)).contains('verified-icon');
        item.uploader = person;
      }
    }
    return item;
  }

  /// Keeps the first of each video, in order.
  static List<VideoItem> _unique(List<VideoItem> items) {
    final seen = <String>{};
    return [
      for (final item in items)
        if (seen.add(item.key)) item,
    ];
  }

  // MARK: Parts of a video page

  /// The player's settings, written into the page as one JSON object.
  static Map<String, Object?>? _flashvars(String html) {
    for (final opening in _ranges(r'\bflashvars_[0-9]+\s*=\s*\{', html)) {
      final text = _balanced(html, opening.end - 1);
      if (text == null) continue;
      final object = _json(utf8.encode(text));
      if (object is Map<String, Object?>) return object;
    }
    return null;
  }

  /// The text from an opening brace to the brace that closes it, minding braces inside quoted text.
  static String? _balanced(String text, int start) {
    var depth = 0;
    var quoted = false;
    var escaping = false;
    for (var index = start; index < text.length; index++) {
      final unit = text.codeUnitAt(index);
      if (quoted) {
        if (escaping) {
          escaping = false;
        } else if (unit == 0x5C) {
          escaping = true;
        } else if (unit == 0x22) {
          quoted = false;
        }
      } else if (unit == 0x22) {
        quoted = true;
      } else if (unit == 0x7B) {
        depth += 1;
      } else if (unit == 0x7D) {
        depth -= 1;
        if (depth == 0) return text.substring(start, index + 1);
      }
    }
    return null;
  }

  static VideoPerson? _pageUploader(String html) {
    final info = _block(html, r'<div\b[^>]*class="userInfo"[^>]*>', ['class="userActions"', 'class="video-info-row']);
    if (info == null) return null;
    final links = _matches(r'<a\b([^>]*)>(.*?)</a>', info);
    final m = links.where((link) => _attributes(link[1])['class']?.contains('bolded') == true).firstOrNull ?? links.firstOrNull;
    final person = m == null ? null : _person(_attributes(m[1])['href'], _plainText(m[2]));
    if (person == null) return null;
    person.verified = info.contains('verified-icon');
    person.videoCount = _first(r'<span>\s*([0-9][0-9.,]*[KMB]?)\s+Videos?\s*</span>', info);
    person.subscribers = _first(r'<span>\s*([0-9][0-9.,]*[KMB]?)\s+Subscribers?\s*</span>', info);
    // The picture sits in the box just before the name.
    final start = html.indexOf('class="userInfo"');
    if (start >= 0) {
      final before = _suffix(html.substring(0, start), 1200);
      final box = before.lastIndexOf('class="userAvatar"');
      if (box >= 0) {
        final image = _first(r'<img\b([^>]*)>', before.substring(box + 'class="userAvatar"'.length));
        person.avatarURL = image == null ? null : _picture(_attributes(image));
      }
    }
    return person;
  }

  static VideoStoryboard? _storyboard(Object? value) {
    // `urlPattern` ends in "S{6}.jpg": the number is the last sheet, and every sheet from 0 has that address
    // with its own number. It is `false` when the video has no sheets.
    if (value is! Map<String, Object?>) return null;
    final pattern = value['urlPattern'];
    if (pattern is! String) return null;
    final m = _matches(r'\{([0-9]+)\}', pattern).lastOrNull;
    final last = m == null ? null : int.tryParse(m[1]);
    if (m == null || last == null || last >= 2000) return null;
    final sheets = [
      for (var index = 0; index <= last; index++)
        if (pattern.replaceAll(m[0], '$index') case final url when _isURL(url)) url,
    ];
    final interval = _int(value['samplingFrequency']), width = _int(value['thumbWidth']), height = _int(value['thumbHeight']);
    if (sheets.length != last + 1 || interval == null || interval <= 0 || width == null || height == null || width <= 0 || height <= 0) return null;
    final board = VideoStoryboard(sheets: sheets, interval: interval, tileWidth: width, tileHeight: height);
    final format = value['format'] is String ? (value['format']! as String).toLowerCase() : '';
    final grid = [for (final part in format.split('x')) ?int.tryParse(part)];
    if (grid.length == 2 && grid[0] > 0 && grid[1] > 0) {
      board.columns = grid[0];
      board.rows = grid[1];
    }
    return board;
  }

  static List<double> _heat(Object? value) {
    final counts = [for (final entry in value is List ? value : const []) (_int(entry) ?? 0).toDouble()];
    if (counts.isEmpty) return [];
    // Everyone watches the first seconds, so the first value dwarfs the rest; measuring against it would
    // flatten the whole line. The tallest of the others is the top, and the first is cut down to it.
    final top = (counts.length > 1 ? counts.skip(1) : counts).reduce(math.max);
    if (top <= 0) return [];
    return [for (final count in counts) (count / top).clamp(0.0, 1.0)];
  }

  static List<VideoChapter> _chapters(String text) {
    final result = <VideoChapter>[];
    for (final part in text.split(',')) {
      final colon = part.lastIndexOf(':');
      if (colon < 0) continue;
      final start = int.tryParse(part.substring(colon + 1).trim());
      if (start == null) continue;
      final title = _decode(part.substring(0, colon)).trim();
      if (title.isNotEmpty && !result.any((chapter) => chapter.start == start)) result.add(VideoChapter(title: title, start: start));
    }
    return result..sort((a, b) => a.start.compareTo(b.start));
  }

  // MARK: Small readers

  static String _segment(VideoPersonKind kind) => switch (kind) {
    VideoPersonKind.model => 'model',
    VideoPersonKind.pornstar => 'pornstar',
    VideoPersonKind.channel => 'channels',
    VideoPersonKind.user => 'users',
  };

  static VideoPerson? _person(String? href, String name) {
    if (href == null) return null;
    final m = _matches(r'^(?:https?://[^/]+)?/(model|pornstar|channels|users)/([^/?#]+)', href).firstOrNull;
    if (m == null) return null;
    final kind = switch (m[1].toLowerCase()) {
      'model' => VideoPersonKind.model,
      'pornstar' => VideoPersonKind.pornstar,
      'channels' => VideoPersonKind.channel,
      _ => VideoPersonKind.user,
    };
    final slug = _percentDecoded(m[2]);
    return VideoPerson(kind: kind, slug: slug, name: name.isEmpty ? slug : name);
  }

  /// "/video?c=3" → "3"; "/categories/teen" → "teen"; anything else is not a category.
  static String? _categoryID(String? href) {
    if (href == null) return null;
    final number = _first(r'^(?:https?://[^/]+)?/video\?(?:[^#]*&)?c=([0-9]+)(?:&|#|$)', href);
    if (number != null) return number;
    final name = _first(r'^(?:https?://[^/]+)?/categories/([^/?#]+)', href);
    return name == null ? null : _percentDecoded(name);
  }

  static String _percentDecoded(String text) {
    try {
      return Uri.decodeComponent(text);
    } on Object {
      return text;
    }
  }

  static String? _viewKey(String href) => _first(r'[?&]viewkey=([A-Za-z0-9_-]+)', href);

  /// The picture address of an image tag: the lazy-loading attributes first, never an inline placeholder.
  static String? _picture(Map<String, String> attrs) {
    for (final name in ['data-mediumthumb', 'data-thumb_url', 'data-image', 'data-src', 'src']) {
      final text = attrs[name];
      if (text == null || text.isEmpty || text.startsWith('data:')) continue;
      final url = _link(text);
      if (url != null) return url;
    }
    return null;
  }

  /// A preview clip, kept only when it is a kind the system player plays (some are webm).
  static String? _clip(String text) {
    final url = _link(text);
    if (url == null) return null;
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    final dot = path.lastIndexOf('.');
    final extension = dot < 0 || path.lastIndexOf('/') > dot ? '' : path.substring(dot + 1);
    return const ['mp4', 'm4v'].contains(extension) ? url : null;
  }

  static String? _link(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('//')) return _isURL('https:$text') ? 'https:$text' : null;
    if (text.startsWith('/')) return _isURL(base + text) ? base + text : null;
    final url = Uri.tryParse(text);
    if (url == null || !url.scheme.startsWith('http') || !_isURL(text)) return null;
    return text;
  }

  /// An address `URL(string:)` would take.
  static bool _isURL(String text) => text.isNotEmpty && Uri.tryParse(text) != null;

  static bool _looksLikeSite(String html) => html.contains('id="searchInput"') || html.contains('pcVideoListItem') || html.contains('id="headerMainMenu"');

  static DateTime? _date(String text) {
    // `ISO8601DateFormatter` with an offset, or the date alone.
    final full = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})$');
    if (full.hasMatch(text)) return DateTime.tryParse(text)?.toUtc();
    final day = text.length >= 10 ? text.substring(0, 10) : text;
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(day)) return null;
    return DateTime.tryParse('${day}T00:00:00Z');
  }

  /// The website writes the same yes/no as "true", true or 1 in different places.
  static bool _flag(Object? value) {
    if (value is String) return const ['true', '1', 'yes'].contains(value.toLowerCase());
    if (value is bool) return value;
    if (value is num) return value != 0;
    return false;
  }

  static int? _int(Object? value) {
    if (value is String) {
      final trimmed = value.trim();
      final whole = int.tryParse(trimmed);
      if (whole != null) return whole;
      final number = double.tryParse(value);
      return number != null && number.isFinite ? number.truncate() : null;
    }
    if (value is bool) return value ? 1 : 0;
    if (value is num) return value.isFinite ? value.truncate() : null;
    return null;
  }

  /// A stream's height: its own field, or the quality name ("720") when the field is missing.
  static int _height(Map<String, Object?> entry) {
    final height = _int(entry['height']);
    if (height != null && height > 0) return height;
    final quality = _int(entry['quality']);
    if (quality != null) return quality;
    final list = entry['quality'];
    final values = [for (final value in list is List ? list : const []) ?_int(value)];
    return values.isEmpty ? 0 : values.reduce(math.max);
  }

  static String _address(String path, List<(String, String)> query) {
    if (query.isEmpty) return base + path;
    return '$base$path?${query.map((pair) => '${_escaped(pair.$1, path: false)}=${_escaped(pair.$2, path: false)}').join('&')}';
  }

  /// Percent-escapes one piece of an address. In a query the website wants spaces as "+",
  /// so a real "+" has to be escaped or it would be read back as a space.
  static String _escaped(String text, {required bool path}) {
    const allowed = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~';
    final buffer = StringBuffer();
    for (final byte in utf8.encode(text)) {
      final character = String.fromCharCode(byte);
      if (byte < 128 && allowed.contains(character)) {
        buffer.write(character);
      } else if (!path && byte == 0x20) {
        buffer.write('+');
      } else {
        buffer.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    return buffer.toString();
  }

  // MARK: Text tools

  static final _expressions = <String, RegExp>{};

  static RegExp _expression(String pattern) => _expressions[pattern] ??= RegExp(pattern, caseSensitive: false, dotAll: true);

  static Object? _json(List<int> data) {
    try {
      return jsonDecode(utf8.decode(data, allowMalformed: true));
    } on Object {
      return null;
    }
  }

  /// Every match with its groups; a group that took no part is "".
  static List<List<String>> _matches(String pattern, String string) => [
    for (final match in _expression(pattern).allMatches(string)) [for (var group = 0; group <= match.groupCount; group++) match.group(group) ?? ''],
  ];

  /// The first group of the first match.
  static String? _first(String pattern, String string) {
    final match = _expression(pattern).firstMatch(string);
    if (match == null || match.groupCount < 1) return null;
    return match.group(1);
  }

  static List<RegExpMatch> _ranges(String pattern, String string) => _expression(pattern).allMatches(string).toList();

  static String _suffix(String text, int count) => text.length <= count ? text : text.substring(text.length - count);

  /// Cuts the text at every opening tag that matches: each piece is the tag and what follows up to the next one.
  static List<({String tag, String body})> _pieces(String string, String pattern) {
    final starts = _ranges(pattern, string);
    return [
      for (final (index, match) in starts.indexed)
        (tag: match[0]!, body: string.substring(match.end, index + 1 < starts.length ? starts[index + 1].start : string.length)),
    ];
  }

  /// What follows the first opening tag that matches, up to the nearest of the end marks.
  static String? _block(String html, String pattern, List<String> marks) {
    final opening = _ranges(pattern, html).firstOrNull;
    if (opening == null) return null;
    final rest = html.substring(opening.end);
    final ends = [
      for (final mark in marks)
        if (rest.indexOf(mark) case final index when index >= 0) index,
    ];
    final end = ends.isEmpty ? math.min(4000, rest.length) : ends.reduce(math.min);
    return rest.substring(0, end);
  }

  static Map<String, String> _attributes(String tag) {
    final result = <String, String>{};
    for (final m in _matches(r'''([a-z0-9_:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')''', tag)) {
      final name = m[1].toLowerCase();
      // A tag that repeats an attribute means its first one, as browsers read it.
      result.putIfAbsent(name, () => _decode(m[2].isEmpty ? m[3] : m[2]));
    }
    return result;
  }

  static const _entities = {
    'amp': '&',
    'quot': '"',
    'apos': "'",
    'lt': '<',
    'gt': '>',
    'nbsp': ' ',
    'rsquo': '’',
    'lsquo': '‘',
    'rdquo': '”',
    'ldquo': '“',
    'hellip': '…',
    'ndash': '–',
    'mdash': '—',
    'copy': '©',
    'reg': '®',
    'trade': '™',
  };

  /// Turns "&amp;", "&#39;" and "&#x27;" back into their characters, each once.
  static String _decode(String value) {
    if (!value.contains('&')) return value;
    return value.replaceAllMapped(_expression(r'&(#x[0-9a-f]+|#[0-9]+|[a-z]+);'), (match) {
      final name = match[1]!.toLowerCase();
      String? replacement;
      if (name.startsWith('#x')) {
        replacement = _scalar(int.tryParse(name.substring(2), radix: 16));
      } else if (name.startsWith('#')) {
        replacement = _scalar(int.tryParse(name.substring(1)));
      } else {
        replacement = _entities[name];
      }
      return replacement ?? match[0]!;
    });
  }

  static String? _scalar(int? value) {
    if (value == null || value < 0 || value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF)) return null;
    return String.fromCharCode(value);
  }

  /// The words of a piece of markup: tags out, entities decoded, runs of blanks made one.
  static String _plainText(String text) => _decode(text.replaceAll(RegExp(r'<[^>]*>'), ' ')).replaceAll(RegExp(r'\s+'), ' ').trim();
}
