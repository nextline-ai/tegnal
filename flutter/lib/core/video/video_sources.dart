import 'tube_client.dart';
import 'tube_parser.dart';
import 'video_models.dart';
import 'video_site_clients.dart';

/// One of the signed-in account's lists of favorite videos on its website.
class VideoFavoriteList {
  const VideoFavoriteList({required this.id, required this.name, required this.path, this.isDefault = false});
  final String id;

  /// As the website names it; empty for the website's one default list.
  final String name;

  /// The list's page on the website.
  final String path;
  final bool isDefault;

  @override
  bool operator ==(Object other) => other is VideoFavoriteList && other.id == id && other.name == name && other.path == path && other.isDefault == isDefault;
  @override
  int get hashCode => Object.hash(id, name, path, isDefault);
  @override
  String toString() => 'VideoFavoriteList($id, $name, $path)';
}

/// What a kind of video website offers its lists, so Explore shows only filters it can apply.
class VideoCapabilities {
  const VideoCapabilities({
    required this.browseSorts,
    required this.searchSorts,
    required this.personSorts,
    required this.periodSorts,
    required this.periods,
    required this.lengths,
    required this.productions,
    required this.hdOnly,
    required this.filtersOnlySearch,
    required this.downloadsHLS,
  });

  final List<VideoSort> browseSorts;
  final List<VideoSort> searchSorts;
  final List<VideoSort> personSorts;

  /// The sorts a period applies to, and the periods offered.
  final Set<VideoSort> periodSorts;
  final List<VideoPeriod> periods;
  final bool lengths;
  final bool productions;
  final bool hdOnly;

  /// Lists take a filter only on the search page (the front page takes no filters).
  final bool filtersOnlySearch;

  /// Downloads keep the HLS stream rather than a plain file: the plain files are small or refused.
  final bool downloadsHLS;
}

extension VideoEngineCapabilities on VideoEngine {
  VideoCapabilities get capabilities => switch (this) {
    VideoEngine.tube => const VideoCapabilities(
      browseSorts: [VideoSort.featured, VideoSort.hot, VideoSort.mostViewed, VideoSort.topRated, VideoSort.newest, VideoSort.longest],
      searchSorts: [VideoSort.featured, VideoSort.newest, VideoSort.mostViewed, VideoSort.topRated, VideoSort.longest],
      personSorts: [VideoSort.newest, VideoSort.mostViewed, VideoSort.topRated, VideoSort.longest],
      periodSorts: {VideoSort.mostViewed, VideoSort.topRated},
      periods: VideoPeriod.values,
      lengths: true,
      productions: true,
      hdOnly: true,
      filtersOnlySearch: false,
      downloadsHLS: false,
    ),
    VideoEngine.scripted => const VideoCapabilities(
      browseSorts: [VideoSort.featured],
      searchSorts: [VideoSort.featured, VideoSort.newest, VideoSort.topRated, VideoSort.mostViewed, VideoSort.longest],
      personSorts: [VideoSort.topRated, VideoSort.newest],
      periodSorts: {VideoSort.featured, VideoSort.newest, VideoSort.topRated, VideoSort.mostViewed, VideoSort.longest},
      periods: [VideoPeriod.day, VideoPeriod.week, VideoPeriod.month, VideoPeriod.all],
      lengths: true,
      productions: false,
      hdOnly: true,
      filtersOnlySearch: true,
      downloadsHLS: true,
    ),
    VideoEngine.hydrated => const VideoCapabilities(
      browseSorts: [VideoSort.featured, VideoSort.newest, VideoSort.mostViewed, VideoSort.topRated],
      searchSorts: [VideoSort.featured, VideoSort.newest, VideoSort.mostViewed, VideoSort.topRated, VideoSort.longest],
      personSorts: [VideoSort.featured, VideoSort.newest],
      periodSorts: {VideoSort.mostViewed, VideoSort.topRated},
      periods: [VideoPeriod.week, VideoPeriod.month, VideoPeriod.all],
      lengths: true,
      productions: false,
      hdOnly: true,
      filtersOnlySearch: true,
      downloadsHLS: true,
    ),
  };
}

/// A connected video website's reader, with what its account offers (`VideoSiteClient` in `VideoSources.swift`).
abstract class VideoSiteClient extends VideoProviding {
  VideoEngine get engine;

  /// The video's page on the website, for sharing.
  String shareURL(String key);

  /// The website's own sign-in page.
  String get signInURL;
  bool isOwn(String? host);

  /// The account's name from a link in a signed-in page, when the website names accounts in addresses.
  String? accountName(String link);

  /// The account's lists of favorite videos.
  Future<List<VideoFavoriteList>> favoriteLists();

  /// One page (1-based) of a favorite list.
  Future<VideoPage> favorites(VideoFavoriteList list, int page);

  /// Everyone the account subscribes to.
  Future<List<VideoPerson>> subscriptions();

  /// Signing in or out changes what every page says.
  void accountChanged();
}

/// A reader pointed at one website's address.
abstract interface class VideoAddressed {
  String get base;
}

/// The readers of the connected video websites: one for each website, made when first asked for.
/// The tube engine keeps its one shared reader ([TubeClient.shared]), pointed at the chosen website.
abstract final class VideoSources {
  static final _clients = <String, VideoSiteClient>{};
  static VideoSite? _chosen;

  /// Tests and fixtures put their own reader in.
  static VideoSiteClient? override;

  /// The chosen website's reader (the tube reader when none is chosen).
  static VideoSiteClient get current {
    final override = VideoSources.override;
    if (override != null) return override;
    final chosen = _chosen;
    return chosen == null ? TubeClient.shared : client(chosen);
  }

  static VideoSite? get currentSite => _chosen;
  static VideoEngine get currentEngine => _chosen?.engine ?? VideoEngine.tube;

  /// What the chosen website's cookies and pages share (its address without "www.").
  static String get currentDomain => _chosen?.domain ?? TubeParser.domain;

  static void select(VideoSite? site) => _chosen = site;

  static VideoSiteClient client(VideoSite site) {
    switch (site.engine) {
      case VideoEngine.tube:
        return TubeClient.shared;
      case VideoEngine.scripted || VideoEngine.hydrated:
        final known = _clients[site.id];
        if (known != null && known is VideoAddressed && (known as VideoAddressed).base == site.baseURL) return known;
        final made = site.engine == VideoEngine.scripted ? ScriptedClient(base: site.baseURL) : HydratedClient(base: site.baseURL);
        _clients[site.id] = made;
        return made;
    }
  }

  /// The reader for a video kept from a website: the website it came from when still connected, else the chosen one.
  static VideoSiteClient clientForItem(VideoItem item, List<VideoSite> sites) {
    final origin = item.origin;
    final site = origin == null ? null : sites.where((site) => site.id == origin).firstOrNull;
    return site == null ? current : client(site);
  }

  /// For tests: back to no website chosen and no readers made.
  static void reset() {
    _clients.clear();
    _chosen = null;
    override = null;
  }
}
