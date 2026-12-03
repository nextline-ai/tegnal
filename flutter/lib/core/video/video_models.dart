import 'dart:math' as math;

import '../support/swift_json.dart';
import 'hydrated_parser.dart';
import 'scripted_parser.dart';
import 'tube_parser.dart';

// Video mode's models, ported from `VideoModels.swift`. Their JSON is the Swift `Codable` shape, so a
// payload written by either app reads in the other: required keys always present, optionals left out when empty.
// Addresses are kept as the text the website gave, so a signed address goes back unchanged.

/// How a video website is read. Websites are connected by their address and recognized by what
/// their pages are made of, never by name; more kinds join here as they are supported.
enum VideoEngine {
  /// Cards with a video key, the player's variables in one object ([TubeParser]).
  tube,

  /// The player set up by a row of script calls, cards with an encoded id ([ScriptedParser]).
  scripted,

  /// The whole page state in one JSON object, stream addresses hidden as hex ([HydratedParser]).
  hydrated;

  /// The short name the connection sheet's type list uses.
  String get shortTitle => switch (this) {
    VideoEngine.tube => 'Tube',
    VideoEngine.scripted => 'Script',
    VideoEngine.hydrated => 'State',
  };

  /// The kind of video website a home page belongs to, by its structure.
  static VideoEngine? recognizing(String html) {
    if (HydratedParser.isPage(html)) return VideoEngine.hydrated;
    if (ScriptedParser.isPage(html)) return VideoEngine.scripted;
    // Lists of cards that carry a video key, a category list by number, and the player's variables.
    const marks = ['data-video-vkey', 'pcVideoListItem', 'videoCategory', 'flashvars_', 'data-mediabook'];
    if (marks.where(html.contains).length >= 2) return VideoEngine.tube;
    // The check this kind of website puts in front of a new visitor is its own, and the reader answers it.
    return TubeParser.isChallenge(html) ? VideoEngine.tube : null;
  }
}

/// A video website the person connected.
class VideoSite {
  const VideoSite({required this.id, required this.name, required this.baseURL, required this.engine});
  final String id;
  final String name;

  /// The website's home address, "https://host".
  final String baseURL;
  final VideoEngine engine;

  /// The address without its scheme or a leading "www.": what its cookies and pages share.
  String get domain => domainOf(baseURL);
  static String domainOf(String url) {
    final host = (Uri.tryParse(url)?.host ?? '').toLowerCase();
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  /// Whether a host is the website's own (its address or one under it).
  static bool owns(String? host, String domain) {
    final bare = host?.toLowerCase().replaceAll(RegExp(r'^\.+|\.+$'), '');
    if (bare == null || bare.isEmpty || domain.isEmpty) return false;
    return bare == domain || bare.endsWith('.$domain');
  }

  /// The home address a typed address stands for.
  static String? home(String url) {
    final parsed = Uri.tryParse(url);
    if (parsed == null || parsed.scheme != 'https' || parsed.host.isEmpty) return null;
    return 'https://${parsed.host.toLowerCase()}';
  }

  factory VideoSite.fromJson(JsonObject json) => VideoSite(
    id: json.string('id'),
    name: json.string('name'),
    baseURL: json.string('baseURL'),
    engine: VideoEngine.values.where((engine) => engine.name == json.string('engine')).firstOrNull ?? (throw SwiftJsonError('Unknown engine')),
  );
  JsonObject toJson() => {'id': id, 'name': name, 'baseURL': baseURL, 'engine': engine.name};
}

/// Who a video belongs to or shows: an uploader's own page, a performer, or a studio's channel.
enum VideoPersonKind { model, pornstar, channel, user }

class VideoPerson {
  VideoPerson({required this.kind, required this.slug, required this.name, this.avatarURL, this.verified = false, this.subscribers, this.videoCount});

  VideoPersonKind kind;

  /// The name in the page address.
  String slug;
  String name;
  String? avatarURL;
  bool verified;

  /// As the website writes them ("482K"), when its page gives them.
  String? subscribers;
  String? videoCount;

  String get id => '${kind.name}/$slug';

  VideoPerson copy() =>
      VideoPerson(kind: kind, slug: slug, name: name, avatarURL: avatarURL, verified: verified, subscribers: subscribers, videoCount: videoCount);

  factory VideoPerson.fromJson(JsonObject json) => VideoPerson(
    kind: _personKind(json.string('kind')),
    slug: json.string('slug'),
    name: json.string('name'),
    avatarURL: json.stringOrNull('avatarURL'),
    verified: json.boolean('verified'),
    subscribers: json.stringOrNull('subscribers'),
    videoCount: json.stringOrNull('videoCount'),
  );

  JsonObject toJson() => <String, Object?>{'kind': kind.name, 'slug': slug, 'name': name, 'verified': verified}
    ..putIfPresent('avatarURL', avatarURL)
    ..putIfPresent('subscribers', subscribers)
    ..putIfPresent('videoCount', videoCount);

  static VideoPersonKind _personKind(String value) =>
      VideoPersonKind.values.where((kind) => kind.name == value).firstOrNull ?? (throw SwiftJsonError('Unknown person kind $value'));

  @override
  bool operator ==(Object other) =>
      other is VideoPerson &&
      other.kind == kind &&
      other.slug == slug &&
      other.name == name &&
      other.avatarURL == avatarURL &&
      other.verified == verified &&
      other.subscribers == subscribers &&
      other.videoCount == videoCount;

  @override
  int get hashCode => Object.hash(kind, slug, name, avatarURL, verified, subscribers, videoCount);

  @override
  String toString() => 'VideoPerson($id, $name)';
}

/// One video in a list. Its picture and preview addresses are signed and stop working within a day,
/// so they are shown from a cache kept by [id], never stored as the way back to the picture.
class VideoItem {
  VideoItem({
    this.site = 'tube',
    required this.key,
    required this.title,
    this.thumbnailURL,
    this.previewURL,
    this.duration = 0,
    this.views,
    this.rating,
    this.uploader,
    this.added,
    this.isHD = false,
    this.origin,
    this.tags,
    this.categories,
  });

  String site;

  /// The tags and category names its own page gives, kept with a saved video so library search
  /// finds it by them. Null until the page has been read.
  List<String>? tags;
  List<String>? categories;

  /// The connected website it was kept from (`VideoSite.id`), set when it enters the library; null for
  /// one kept before websites were told apart, which every website's library shows.
  String? origin;

  /// The website's key for the video's page.
  String key;
  String title;
  String? thumbnailURL;

  /// A short silent clip of the video, played in place of the picture.
  String? previewURL;

  /// In seconds; 0 when the list does not say.
  int duration;
  int? views;

  /// Percent of votes that liked it.
  int? rating;
  VideoPerson? uploader;

  /// When it was added, as the website writes it ("2 days ago").
  String? added;
  bool isHD;

  String get id => '$site:$key';

  VideoItem copy() => VideoItem(
    site: site,
    key: key,
    title: title,
    thumbnailURL: thumbnailURL,
    previewURL: previewURL,
    duration: duration,
    views: views,
    rating: rating,
    uploader: uploader?.copy(),
    added: added,
    isHD: isHD,
    origin: origin,
    tags: tags == null ? null : [...tags!],
    categories: categories == null ? null : [...categories!],
  );

  factory VideoItem.fromJson(JsonObject json) => VideoItem(
    site: json.string('site'),
    key: json.string('key'),
    title: json.string('title'),
    thumbnailURL: json.stringOrNull('thumbnailURL'),
    previewURL: json.stringOrNull('previewURL'),
    duration: json.integer('duration'),
    views: json.integerOrNull('views'),
    rating: json.integerOrNull('rating'),
    uploader: json.objectOrNull('uploader') == null ? null : VideoPerson.fromJson(json.object('uploader')),
    added: json.stringOrNull('added'),
    isHD: json.boolean('isHD'),
    origin: json.stringOrNull('origin'),
    tags: json.stringsOrNull('tags'),
    categories: json.stringsOrNull('categories'),
  );

  JsonObject toJson() => <String, Object?>{'site': site, 'key': key, 'title': title, 'duration': duration, 'isHD': isHD}
    ..putIfPresent('thumbnailURL', thumbnailURL)
    ..putIfPresent('previewURL', previewURL)
    ..putIfPresent('views', views)
    ..putIfPresent('rating', rating)
    ..putIfPresent('uploader', uploader?.toJson())
    ..putIfPresent('added', added)
    ..putIfPresent('origin', origin)
    ..putIfPresent('tags', tags)
    ..putIfPresent('categories', categories);

  @override
  bool operator ==(Object other) =>
      other is VideoItem &&
      other.site == site &&
      other.key == key &&
      other.title == title &&
      other.thumbnailURL == thumbnailURL &&
      other.previewURL == previewURL &&
      other.duration == duration &&
      other.views == views &&
      other.rating == rating &&
      other.uploader == uploader &&
      other.added == added &&
      other.isHD == isHD &&
      other.origin == origin &&
      _sameList(other.tags, tags) &&
      _sameList(other.categories, categories);

  static bool _sameList(List<String>? a, List<String>? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var index = 0; index < a.length; index++) {
      if (a[index] != b[index]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(site, key, title, thumbnailURL, previewURL, duration, views, rating, uploader, added, isHD);

  @override
  String toString() => 'VideoItem($id, $title)';
}

class VideoCategory {
  VideoCategory({required this.id, required this.name, this.imageURL, this.count});

  /// The website's number for the category, or its name in the address for the few that have no number.
  final String id;
  final String name;
  String? imageURL;
  int? count;

  factory VideoCategory.fromJson(JsonObject json) =>
      VideoCategory(id: json.string('id'), name: json.string('name'), imageURL: json.stringOrNull('imageURL'), count: json.integerOrNull('count'));

  JsonObject toJson() => <String, Object?>{'id': id, 'name': name}
    ..putIfPresent('imageURL', imageURL)
    ..putIfPresent('count', count);

  @override
  bool operator ==(Object other) => other is VideoCategory && other.id == id && other.name == name && other.imageURL == imageURL && other.count == count;
  @override
  int get hashCode => Object.hash(id, name, imageURL, count);
}

enum VideoSort { featured, hot, mostViewed, topRated, newest, longest }

enum VideoPeriod { day, week, month, year, all }

enum VideoLength { any, short, medium, long }

enum VideoProduction { any, professional, homemade }

/// What a list is of.
sealed class VideoScope {
  const VideoScope();
}

/// The website's front page.
class VideoHomeScope extends VideoScope {
  const VideoHomeScope();
  @override
  bool operator ==(Object other) => other is VideoHomeScope;
  @override
  int get hashCode => 1;
}

class VideoBrowseScope extends VideoScope {
  const VideoBrowseScope();
  @override
  bool operator ==(Object other) => other is VideoBrowseScope;
  @override
  int get hashCode => 2;
}

class VideoCategoryScope extends VideoScope {
  const VideoCategoryScope(this.category);
  final VideoCategory category;
  @override
  bool operator ==(Object other) => other is VideoCategoryScope && other.category == category;
  @override
  int get hashCode => Object.hash(3, category);
}

class VideoSearchScope extends VideoScope {
  const VideoSearchScope(this.text);
  final String text;
  @override
  bool operator ==(Object other) => other is VideoSearchScope && other.text == text;
  @override
  int get hashCode => Object.hash(4, text);
}

class VideoPersonScope extends VideoScope {
  const VideoPersonScope(this.person);
  final VideoPerson person;
  @override
  bool operator ==(Object other) => other is VideoPersonScope && other.person == person;
  @override
  int get hashCode => Object.hash(5, person);
}

/// What a list of videos is asked for.
class VideoFeedRequest {
  const VideoFeedRequest({
    this.scope = const VideoBrowseScope(),
    this.sort = VideoSort.featured,
    this.period = VideoPeriod.all,
    this.length = VideoLength.any,
    this.production = VideoProduction.any,
    this.hdOnly = false,
  });

  final VideoScope scope;
  final VideoSort sort;

  /// Applies to most viewed and top rated.
  final VideoPeriod period;
  final VideoLength length;
  final VideoProduction production;
  final bool hdOnly;

  VideoFeedRequest copyWith({VideoScope? scope, VideoSort? sort, VideoPeriod? period, VideoLength? length, VideoProduction? production, bool? hdOnly}) =>
      VideoFeedRequest(
        scope: scope ?? this.scope,
        sort: sort ?? this.sort,
        period: period ?? this.period,
        length: length ?? this.length,
        production: production ?? this.production,
        hdOnly: hdOnly ?? this.hdOnly,
      );

  @override
  bool operator ==(Object other) =>
      other is VideoFeedRequest &&
      other.scope == scope &&
      other.sort == sort &&
      other.period == period &&
      other.length == length &&
      other.production == production &&
      other.hdOnly == hdOnly;

  @override
  int get hashCode => Object.hash(scope, sort, period, length, production, hdOnly);
}

class VideoPage {
  const VideoPage({required this.items, required this.hasMore, this.total});
  final List<VideoItem> items;
  final bool hasMore;

  /// How many the website says match, when it says.
  final int? total;
}

enum VideoStreamKind { hls, mp4 }

class VideoStream {
  const VideoStream({required this.kind, required this.height, required this.width, required this.url});
  final VideoStreamKind kind;
  final int height;
  final int width;
  final String url;

  @override
  bool operator ==(Object other) => other is VideoStream && other.kind == kind && other.height == height && other.width == width && other.url == url;
  @override
  int get hashCode => Object.hash(kind, height, width, url);
}

/// A tile's place in a picture sheet, in pixels.
class VideoTileRect {
  const VideoTileRect(this.x, this.y, this.width, this.height);
  final int x;
  final int y;
  final int width;
  final int height;

  @override
  bool operator ==(Object other) => other is VideoTileRect && other.x == x && other.y == y && other.width == width && other.height == height;
  @override
  int get hashCode => Object.hash(x, y, width, height);
  @override
  String toString() => 'VideoTileRect($x, $y, $width, $height)';
}

/// The grid pictures a seek bar previews from: every [interval] seconds one tile, [columns] × [rows] to a sheet.
class VideoStoryboard {
  VideoStoryboard({required this.sheets, required this.interval, required this.tileWidth, required this.tileHeight, this.columns = 5, this.rows = 5});
  final List<String> sheets;
  final int interval;
  final int tileWidth;
  final int tileHeight;
  int columns;
  int rows;

  /// The sheet and the tile's place in it (in pixels) for a moment in the video.
  ({String sheet, VideoTileRect rect})? tile(double seconds) {
    if (interval <= 0 || columns <= 0 || rows <= 0 || sheets.isEmpty || !seconds.isFinite) return null;
    final perSheet = columns * rows;
    final last = sheets.length * perSheet - 1;
    final index = math.min(last, math.max(0, seconds.truncate() ~/ interval));
    final place = index % perSheet;
    return (sheet: sheets[index ~/ perSheet], rect: VideoTileRect((place % columns) * tileWidth, (place ~/ columns) * tileHeight, tileWidth, tileHeight));
  }
}

/// A moment the uploader named.
class VideoChapter {
  const VideoChapter({required this.title, required this.start});
  final String title;
  final int start;

  @override
  bool operator ==(Object other) => other is VideoChapter && other.title == title && other.start == start;
  @override
  int get hashCode => Object.hash(title, start);
  @override
  String toString() => 'VideoChapter($title, $start)';
}

/// Everything a video's own page tells: what to play and what to show around it.
class VideoDetail {
  VideoDetail({required this.item});
  VideoItem item;
  List<VideoStream> streams = [];

  /// Asks the website for plain files of the video, when it offers them besides the streams.
  String? filesURL;
  VideoStoryboard? storyboard;

  /// How much each stretch of the video is watched again, 0 to 1, one value per [heatInterval] seconds.
  List<double> heat = [];
  int heatInterval = 5;
  List<VideoChapter> chapters = [];
  List<String> tags = [];
  List<VideoCategory> categories = [];
  List<VideoPerson> performers = [];
  int? likes;
  int? dislikes;
  DateTime? uploaded;
  bool isVertical = false;
  List<VideoItem> related = [];

  /// The website's address for more related videos.
  String? relatedURL;
}

class VideoSuggestions {
  VideoSuggestions({List<String>? queries, List<VideoPerson>? people}) : queries = queries ?? [], people = people ?? [];
  final List<String> queries;
  final List<VideoPerson> people;
}

enum VideoErrorKind {
  /// The video was removed or turned off by its uploader or the website.
  removed,

  /// The website does not show it in this country.
  regionBlocked,

  /// Only for paying members.
  membersOnly,

  /// The website keeps this network out, or wants a browser to prove itself.
  blocked,

  /// The page came back, but not in a form this app reads.
  unreadable,
  http,
}

class VideoError implements Exception {
  const VideoError(this.kind, [this.status = 0]);
  static const removed = VideoError(VideoErrorKind.removed);
  static const regionBlocked = VideoError(VideoErrorKind.regionBlocked);
  static const membersOnly = VideoError(VideoErrorKind.membersOnly);
  static const blocked = VideoError(VideoErrorKind.blocked);
  static const unreadable = VideoError(VideoErrorKind.unreadable);

  final VideoErrorKind kind;
  final int status;

  @override
  bool operator ==(Object other) => other is VideoError && other.kind == kind && other.status == status;
  @override
  int get hashCode => Object.hash(kind, status);
  @override
  String toString() => 'VideoError.${kind.name}${kind == VideoErrorKind.http ? '($status)' : ''}';
}

/// A website videos are read from.
abstract class VideoProviding {
  Future<VideoPage> feed(VideoFeedRequest request, int page);
  Future<VideoDetail> detail(String key);

  /// Drops what is remembered of a video's page, whose stream addresses stopped working.
  Future<void> forget(String key) async {}

  /// Drops the lists remembered for a short while, so a pull to refresh asks the website again.
  Future<void> forgetLists() async {}

  /// More videos like one, from the address its page gave.
  Future<List<VideoItem>> related(VideoDetail detail);

  /// Plain files of a video, largest first, for stills and, later, for saving it to the device.
  Future<List<VideoStream>> files(VideoDetail detail);
  Future<List<VideoCategory>> categories();
  Future<VideoSuggestions> suggestions(String text);

  /// What is searched for most right now.
  Future<List<String>> trending();

  /// A person's page header: picture, counts.
  Future<VideoPerson> profile(VideoPerson person);

  /// The headers the website's media hosts ask of a player.
  Map<String, String> get playbackHeaders;
}

abstract final class VideoFormat {
  /// 754 → "12:34"; 3723 → "1:02:03".
  static String duration(int seconds) {
    final value = math.max(0, seconds);
    final h = value ~/ 3600, m = value ~/ 60 % 60, s = value % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }

  /// "12:34" → 754; "1:02:03" → 3723.
  static int seconds(String text) {
    final parts = text.trim().split(':').map((part) => int.tryParse(part) ?? 0).toList();
    if (parts.isEmpty || parts.length > 3) return 0;
    return parts.fold(0, (total, part) => total * 60 + part);
  }

  /// "2.8M" → 2_800_000; "13.1K" → 13_100; "305,699" → 305_699.
  static int? count(String text) {
    final cleaned = text.trim().replaceAll(',', '').toUpperCase();
    if (cleaned.isEmpty) return null;
    final last = cleaned[cleaned.length - 1];
    final scale = switch (last) {
      'K' => 1e3,
      'M' => 1e6,
      'B' => 1e9,
      _ => null,
    };
    if (scale == null) return int.tryParse(cleaned) ?? double.tryParse(cleaned)?.truncate();
    final number = double.tryParse(cleaned.substring(0, cleaned.length - 1));
    return number == null ? null : (number * scale).round();
  }
}
