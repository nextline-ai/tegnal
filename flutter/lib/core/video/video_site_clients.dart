import 'dart:convert';

import 'hydrated_parser.dart';
import 'scripted_parser.dart';
import 'video_account.dart';
import 'video_markup.dart';
import 'video_models.dart';
import 'video_sources.dart';
import 'video_transport.dart';

/// The parts the scripted and hydrated readers share (`VideoSiteClients.swift`): one polite transport per
/// website, a short memory of video pages (their stream addresses last a few hours), and the HLS master
/// playlist opened into one stream per picture height so quality can be chosen and downloads can pick one.
class VideoPageMemory {
  VideoPageMemory({DateTime Function()? now}) : _now = now ?? DateTime.now;
  final DateTime Function() _now;
  final _details = <String, ({VideoDetail value, DateTime at})>{};
  final _pending = <String, Future<VideoDetail>>{};
  static const life = Duration(minutes: 20);

  Future<VideoDetail> detail(String key, Future<VideoDetail> Function() load) async {
    final cached = _details[key];
    if (cached != null && _now().difference(cached.at) < life) return cached.value;
    final pending = _pending[key];
    if (pending != null) return pending;
    final task = load();
    _pending[key] = task;
    try {
      final value = await task;
      _details[key] = (value: value, at: _now());
      if (_details.length > 40) {
        final oldest = _details.entries.reduce((a, b) => a.value.at.isBefore(b.value.at) ? a : b).key;
        _details.remove(oldest);
      }
      return value;
    } finally {
      if (identical(_pending[key], task)) _pending.remove(key);
    }
  }

  void forget(String key) => _details.remove(key);
  void clear() => _details.clear();
}

Map<String, String> Function() _accountCookies(String base) {
  final domain = VideoSite.domainOf(base);
  return () => VideoAccount.cookiesFor(domain);
}

String _origin(String base) => base.replaceAll(RegExp(r'/+$'), '');

/// Reads a scripted video website ([ScriptedParser]).
class ScriptedClient extends VideoSiteClient implements VideoAddressed {
  ScriptedClient({required this.base, VideoSend? send, Map<String, String> Function()? account, VideoSolve? solve})
    : parser = ScriptedParser(base: base),
      transport = VideoTransport(base: () => base, send: send, account: account ?? _accountCookies(base), solve: solve);

  @override
  final String base;
  final ScriptedParser parser;
  final VideoTransport transport;
  final _memory = VideoPageMemory();
  ({List<VideoCategory> value, DateTime at})? _categoryList;

  @override
  VideoEngine get engine => VideoEngine.scripted;

  @override
  Map<String, String> get playbackHeaders => {'Referer': '${_origin(base)}/'};

  @override
  String shareURL(String key) => parser.videoURL(key);
  @override
  String get signInURL => parser.signInURL;
  @override
  bool isOwn(String? host) => VideoSite.owns(host, VideoSite.domainOf(base));
  @override
  String? accountName(String link) => null;

  @override
  Future<VideoPage> feed(VideoFeedRequest request, int page) async {
    final url = parser.feedURL(request, page);
    if (request.scope case VideoPersonScope(:final person)) {
      final reply = await transport.data(
        url,
        kind: VideoRequestKind.xhr(requestedWith: true),
        referer: parser.profileURL(person),
        cacheFor: const Duration(minutes: 3),
      );
      return parser.personPage(reply.body, person);
    }
    return parser.page(await transport.text(url, cacheFor: const Duration(minutes: 3)));
  }

  @override
  Future<VideoDetail> detail(String key) => _memory.detail(key, () async {
    final detail = parser.detail(await transport.text(parser.videoURL(key)), key);
    return VideoHLS.expand(detail, (url) => transport.text(url, kind: VideoRequestKind.xhr(requestedWith: false)));
  });

  @override
  Future<void> forget(String key) async {
    _memory.forget(key);
    transport.forget(parser.videoURL(key));
  }

  @override
  Future<void> forgetLists() async => transport.forgetAll();

  @override
  Future<List<VideoItem>> related(VideoDetail detail) async => [];

  @override
  Future<List<VideoStream>> files(VideoDetail detail) async =>
      detail.streams.where((stream) => stream.kind == VideoStreamKind.mp4).toList()..sort((a, b) => b.height.compareTo(a.height));

  @override
  Future<List<VideoCategory>> categories() async {
    final cached = _categoryList;
    if (cached != null && DateTime.now().difference(cached.at) < const Duration(hours: 24)) return cached.value;
    final value = parser.categories(await transport.text(base, cacheFor: const Duration(minutes: 3)));
    _categoryList = (value: value, at: DateTime.now());
    return value;
  }

  @override
  Future<VideoSuggestions> suggestions(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return VideoSuggestions();
    final reply = await transport.data(parser.suggestionsURL(trimmed), kind: VideoRequestKind.xhr(requestedWith: true), cacheFor: const Duration(minutes: 10));
    return parser.suggestions(reply.body);
  }

  @override
  Future<List<String>> trending() async => [];

  @override
  Future<VideoPerson> profile(VideoPerson person) async =>
      parser.profile(await transport.text(parser.profileURL(person), cacheFor: const Duration(minutes: 10)), person);

  // MARK: The signed-in account

  @override
  Future<List<VideoFavoriteList>> favoriteLists() async {
    final html = await transport.text(parser.playlistsURL);
    if (parser.isSignedOut(html)) throw VideoError.membersOnly;
    final lists = parser.favoriteLists(html);
    return lists.isEmpty ? const [VideoFavoriteList(id: 'favorites', name: '', path: '/account/activities/favorite', isDefault: true)] : lists;
  }

  @override
  Future<VideoPage> favorites(VideoFavoriteList list, int page) async {
    final html = await transport.text(parser.favoritesURL(list, page));
    if (parser.isSignedOut(html)) throw VideoError.membersOnly;
    return parser.page(html);
  }

  @override
  Future<List<VideoPerson>> subscriptions() async {
    final people = <VideoPerson>[];
    for (var page = 1; page <= 5; page++) {
      final found = parser.subscriptions(await transport.text(parser.subscriptionsURL(page)));
      final fresh = found.where((person) => !people.any((other) => other.id == person.id)).toList();
      if (fresh.isEmpty) break;
      people.addAll(fresh);
    }
    return people;
  }

  @override
  void accountChanged() {
    transport.reset();
    _memory.clear();
    _categoryList = null;
  }
}

/// Reads a hydrated video website ([HydratedParser]).
class HydratedClient extends VideoSiteClient implements VideoAddressed {
  HydratedClient({required this.base, VideoSend? send, Map<String, String> Function()? account, VideoSolve? solve})
    : parser = HydratedParser(base: base),
      // The website's own script answers its request check with this pair; the reader does the same.
      transport = VideoTransport(base: () => base, send: send, cookies: const {'x_csrf_token': '1'}, account: account ?? _accountCookies(base), solve: solve);

  @override
  final String base;
  final HydratedParser parser;
  final VideoTransport transport;
  final _memory = VideoPageMemory();
  ({List<VideoCategory> value, DateTime at})? _categoryList;

  @override
  VideoEngine get engine => VideoEngine.hydrated;

  @override
  Map<String, String> get playbackHeaders => {'Referer': '${_origin(base)}/', 'Origin': _origin(base)};

  @override
  String shareURL(String key) => parser.videoURL(key);
  @override
  String get signInURL => parser.signInURL;
  @override
  bool isOwn(String? host) => VideoSite.owns(host, VideoSite.domainOf(base));
  @override
  String? accountName(String link) => HydratedParser.accountName(link);

  @override
  Future<VideoPage> feed(VideoFeedRequest request, int page) async {
    final found = parser.page(await transport.text(parser.feedURL(request, page), cacheFor: const Duration(minutes: 3)));
    if (request.scope case VideoPersonScope(:final person)) {
      for (final item in found.items) {
        item.uploader ??= person;
      }
    }
    return found;
  }

  @override
  Future<VideoDetail> detail(String key) => _memory.detail(key, () async {
    final detail = parser.detail(await transport.text(parser.videoURL(key)), key);
    return VideoHLS.expand(detail, (url) => transport.text(url, kind: VideoRequestKind.xhr(requestedWith: false)));
  });

  @override
  Future<void> forget(String key) async {
    _memory.forget(key);
    transport.forget(parser.videoURL(key));
  }

  @override
  Future<void> forgetLists() async => transport.forgetAll();

  @override
  Future<List<VideoItem>> related(VideoDetail detail) async => [];

  /// The plain files are tied to the address that read the page and refused to anyone else: there are none to offer.
  @override
  Future<List<VideoStream>> files(VideoDetail detail) async => [];

  @override
  Future<List<VideoCategory>> categories() async {
    final cached = _categoryList;
    if (cached != null && DateTime.now().difference(cached.at) < const Duration(hours: 24)) return cached.value;
    final value = parser.categories(await transport.text(parser.categoriesURL, cacheFor: const Duration(minutes: 10)));
    _categoryList = (value: value, at: DateTime.now());
    return value;
  }

  @override
  Future<VideoSuggestions> suggestions(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return VideoSuggestions();
    final token = transport.cookie('x_csrf_token') ?? '1';
    final reply = await transport.data(
      parser.suggestionsURL(trimmed),
      kind: VideoRequestKind.xhr(requestedWith: true),
      headers: {'x-csrf-token': token},
      cacheFor: const Duration(minutes: 10),
    );
    return parser.suggestions(reply.body);
  }

  @override
  Future<List<String>> trending() async => [];

  @override
  Future<VideoPerson> profile(VideoPerson person) async =>
      parser.profile(await transport.text(parser.profileURL(person), cacheFor: const Duration(minutes: 3)), person);

  // MARK: The signed-in account

  @override
  Future<List<VideoFavoriteList>> favoriteLists() async {
    final reply = await transport.data(VideoMarkup.address(base, parser.favoritesList.path));
    if (_isSignInPage(reply)) throw VideoError.membersOnly;
    return parser.favoriteLists(utf8.decode(reply.body, allowMalformed: true));
  }

  @override
  Future<VideoPage> favorites(VideoFavoriteList list, int page) async {
    final reply = await transport.data(parser.favoritesURL(list, page));
    if (_isSignInPage(reply)) throw VideoError.membersOnly;
    return parser.page(utf8.decode(reply.body, allowMalformed: true));
  }

  @override
  Future<List<VideoPerson>> subscriptions() async {
    final reply = await transport.data(parser.subscriptionsURL);
    if (_isSignInPage(reply)) throw VideoError.membersOnly;
    return parser.subscriptions(utf8.decode(reply.body, allowMalformed: true));
  }

  @override
  void accountChanged() {
    transport.reset();
    _memory.clear();
    _categoryList = null;
  }

  /// The account pages send a visitor who is not signed in to the sign-in page.
  static bool _isSignInPage(VideoReply reply) => reply.url.path.startsWith('/login');
}
