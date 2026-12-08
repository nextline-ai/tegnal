import '../content/cloud_translation_view.dart';
import '../content/comic_text_settings_view.dart';
import '../../core/content/comic_text_models.dart';
import '../../core/censor/censor_settings.dart';
import '../../core/censor/censor_engine.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/local_folders/local_folder_images.dart';
import '../../core/local_folders/local_folders.dart';

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/booru/booru_client.dart';
import '../../core/booru/booru_models.dart';
import '../../core/booru/booru_browser.dart';
import '../../core/booru/booru_support.dart';
import '../../core/challenge/challenge_engine.dart';
import '../../core/support/app_share.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../../core/taste/taste_models.dart';
import '../../core/taste/taste_viewing.dart';
import '../content/content_bookmark.dart';
import '../content/viewer_dismiss.dart';
import '../content/reader_guide_overlay.dart';
import '../content/reader_long_page.dart';
import '../content/reader_models.dart';
import '../content/reader_view.dart' show ReaderMenuGlass, ReaderScreen, ReaderSettingsView;
import '../content/work_save_feedback.dart';
import '../design/app_sheet.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../challenge/challenge_play_view.dart' show ChallengeViewerControls;
import 'booru_common.dart';
import 'booru_favorites_view.dart';
import 'booru_media_view.dart';
import 'booru_post_details.dart';
import '../design/alert_dialog.dart';
import '../content/image_translation.dart';
import '../content/reader_translation.dart';
import 'booru_settings_views.dart';
import '../content/viewer_quick_menu.dart';
import '../../core/content/recent_works.dart';
import '../../core/support/app_platform.dart';
import '../design/desktop_input.dart';
import '../../core/support/store_review.dart';
import '../design/announce.dart';
import '../chat/chat_pet_view.dart' show ChatHandoffCloser, ChatPet, ChatPetPlace;
import '../../core/usage/usage_ledger.dart';
import '../../core/usage/usage_recorder.dart';
import '../design/layout_metrics.dart';

/// The next page of a feed, handed to an open viewer.
class BooruViewerBatch {
  const BooruViewerBatch({required this.posts, required this.hasMore, this.failure});
  final List<BooruPost> posts;
  final bool hasMore;
  final String? failure;
}

/// `BooruPostView`: one image or video at a time on black, moving through the list it was
/// opened from and loading the feed's next page at its end.
class BooruPostView extends StatefulWidget {
  const BooruPostView({
    super.key,
    required this.booru,
    required this.post,
    required this.posts,
    required this.discovery,
    this.loadMore,
    this.willClose,
    this.source,
    this.challenge,
    this.challengeControls,
  });

  final BooruContext booru;
  final BooruPost post;
  final List<BooruPost> posts;
  final DiscoveryContext discovery;
  final Future<BooruViewerBatch> Function()? loadMore;
  final ValueChanged<BooruPost>? willClose;

  /// Where details and notes come from, when not the image servers themselves.
  final BooruProviding? source;

  /// A challenge being played over its reference: the viewer shows its controls, makes
  /// the shown image its reference, and closes when the challenge ends.
  final ChallengeSessionController? challenge;

  /// Shown in place of the roulette's viewer controls while [challenge] runs (a chatbot exercise has its own).
  final Widget? challengeControls;

  /// Opens the viewer full screen over everything, as `fullScreenCover` does.
  static Future<void> open(
    BuildContext context, {
    required BooruContext booru,
    required BooruPost post,
    required List<BooruPost> posts,
    required DiscoveryContext discovery,
    Future<BooruViewerBatch> Function()? loadMore,
    ValueChanged<BooruPost>? willClose,
    BooruProviding? source,
    ChallengeSessionController? challenge,
    Widget? challengeControls,
  }) => Navigator.of(context, rootNavigator: true).push<void>(
    ViewerRoute<void>(
      builder: (context) => BooruPostView(
        booru: booru,
        post: post,
        posts: posts,
        discovery: discovery,
        loadMore: loadMore,
        willClose: willClose,
        source: source,
        challenge: challenge,
        challengeControls: challengeControls,
      ),
    ),
  );

  @override
  State<BooruPostView> createState() => _BooruPostViewState();
}

class _BooruPostViewState extends State<BooruPostView> with TickerProviderStateMixin {
  late List<BooruPost> _posts = [...widget.posts];
  late BooruPost _post = widget.post;
  late final _access = BooruViewerAccessNavigation(
    removedIDs: {
      for (final post in widget.posts)
        if (post.isRemoved) post.id,
    },
  );
  /// Original Image, switched for the picture on screen; starts as the Image Quality setting says.
  late bool _original = _imageQuality == BooruImageQuality.original;
  bool _menuVisible = false;

  /// The server's reason for a failed load, shown on the failure screen until the post changes.
  String? _connectionFailure;
  String? _connectionFailurePost;

  bool _sheetOpen = false;
  bool _zoomed = false;
  bool _exiting = false;
  String _mediaStatus = 'loading';
  bool _showsLoading = false;
  Timer? _loadingTimer;
  int _retry = 0;
  String? _refreshedMediaID;
  List<BooruNote> _notes = [];
  String? _notesError;
  String? _loadedNotesKey;
  String? _toast;
  Timer? _toastTimer;

  /// A tap looking past pictures the censor window shows nothing of: which search is current, and whether it is still
  /// looking (the viewer says so at the bottom).
  int _shownSearch = 0;
  bool _seekingShown = false;

  /// Translation mode over every post as it comes into view, as the comics reader translates pages.
  late final _translation = ReaderTranslationSession(_booru.booruDefaults, usageArea: UsageArea.image)..addListener(_translationChanged);
  bool _showsTranslationBar = false;
  final _translationViewport = TranslationViewport();

  /// Both AI and standard translation stay on while posts change; standard skips the AI model's rewrite.
  ReaderTranslationMode get _translationMode =>
      !_translation.isOn ? ReaderTranslationMode.off : (_translation.usesAI ? ReaderTranslationMode.ai : ReaderTranslationMode.standard);
  Timer? _autoTimer;

  /// A long image is moved through by taps on the side and auto-advance before the next one shows (`ReaderLongPage`).
  final _longPages = ReaderLongPages();
  late final _dismiss = ViewerDismiss(vsync: this);
  bool _loadingMore = false;
  late bool _hasMore = widget.loadMore != null;
  String? _requestedFromID;
  final _guide = ReaderGuideSession();
  final _viewing = TasteViewingSession();
  bool _pendingGuide = false;
  final _menuKey = GlobalKey();

  BooruContext get _booru => widget.booru;
  Preferences get _defaults => _booru.booruDefaults;
  BooruServer get _server => _booru.server(_post.serverID) ?? _booru.store.servers.first;
  int get _index => math.max(0, _posts.indexWhere((post) => post.id == _post.id));
  bool get _rtl => _defaults.boolean('reader.rtl') ?? false;
  bool get _bottomMenu => _defaults.boolean('reader.bottomMenu') ?? false;
  bool get _pageNumber => _defaults.boolean('reader.pageNumber') ?? false;
  bool get _keepAwake => _defaults.boolean('reader.keepAwake') ?? true;
  double get _dimming => (_defaults.object('reader.dimming') as num?)?.toDouble() ?? 0;
  bool get _tapNavigation => _defaults.boolean('reader.tapNavigation') ?? true;
  bool get _autoAdvance => _defaults.boolean('reader.autoAdvance') ?? false;
  double get _autoSeconds => (_defaults.object('reader.autoSeconds') as num?)?.toDouble() ?? 10;
  BooruImageQuality get _imageQuality => BooruImageQuality.stored(_defaults, BooruImageQuality.viewerKey);

  /// The level the picture on screen loads at: Original Image overrides the setting either way.
  BooruImageQuality get _shownQuality => _original
      ? BooruImageQuality.original
      : _imageQuality == BooruImageQuality.original
      ? BooruImageQuality.automatic
      : _imageQuality;
  bool get _showNotes => _defaults.boolean('booru.showNotes') ?? true;
  bool get _helpHidden => _defaults.boolean(ReaderSettingKeys.helpHidden) ?? false;
  bool get _active => !_exiting && !_sheetOpen;
  bool get _resolvesMissingMedia => _server.engine.usesGelbooruPages || _server.engine == BooruEngine.danbooru;
  String? get _viewerURL => _post.viewerURL(quality: _shownQuality);
  bool get _mediaReady => const {'ready', 'playing', 'ended'}.contains(_mediaStatus);
  bool get _removed => _post.isRemoved || _mediaStatus == 'removed';
  bool get _mediaActive => _active && !_removed && _booru.store.isVisible(_post) && !_access.restrictedIDs.contains(_post.id);

  @override
  void initState() {
    super.initState();
    // The rating prompt waits until this screen closes.
    StoreReview.shared.play(this, true);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    ReaderScreen.keepAwake(_keepAwake);
    widget.challenge?.addListener(_challengeChanged);
    _postChanged();
    if (_post.isVideo && !(_defaults.boolean('booru.videoMenuHintSeen') ?? false)) {
      _defaults.set('booru.videoMenuHintSeen', true);
      _showToast(L10n.text('Tap with two fingers for the video menu'));
    }
  }

  @override
  void dispose() {
    StoreReview.shared.play(this, false);
    _dismiss.dispose();
    widget.challenge?.removeListener(_challengeChanged);
    _loadingTimer?.cancel();
    _toastTimer?.cancel();
    _autoTimer?.cancel();
    _translation
      ..removeListener(_translationChanged)
      ..dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    ReaderScreen.keepAwake(false);
    super.dispose();
  }

  BooruProviding get _source => widget.source ?? _booru.source;

  /// A challenge that resets or ends takes its reference viewer with it.
  void _challengeChanged() {
    final phase = widget.challenge?.session.phase;
    if (phase == ChallengePhase.idle || phase == ChallengePhase.ended) {
      _close();
    } else if (mounted) {
      setState(() {});
    }
  }

  // MARK: Post changes

  void _postChanged() {
    widget.challenge?.select(_post);
    if (_booru.store.confirmedGoldRestrictedIDs.contains(_post.id)) {
      scheduleMicrotask(() => _skipGoldRestricted(_post.id));
      return;
    }
    _booru.store.observeTaste(_post, widget.discovery);
    if (widget.challenge == null) {
      RecentImages.shared?.opened(_post);
      UsageRecorder.shared.add(UsageKind.opened, UsageArea.image);
    }
    _viewing.resume();
    _scheduleLoadingIndicator();
    _resolveCurrentPost();
    _followTranslation();
  }

  void _scheduleLoadingIndicator() {
    _loadingTimer?.cancel();
    _showsLoading = false;
    final url = _viewerURL;
    if (url != null && _booru.viewerImages.cached(url, _server) != null) return;
    final id = _post.id;
    _loadingTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted && _post.id == id && (_mediaStatus == 'loading' || _loadingMore && _requestedFromID != null)) setState(() => _showsLoading = true);
    });
  }

  void _status(String status, String postID) {
    if (_post.id != postID || _access.restrictedIDs.contains(postID)) return;
    setState(() {
      _mediaStatus = status;
      if (status != 'loading') _showsLoading = false;
    });
    if (_mediaReady) {
      _loadNotes();
      _maybeStartGuide();
      _preloadNeighbor();
      if (_index >= _posts.length - 5) Timer(const Duration(milliseconds: 200), _requestMore);
    }
    if (status == 'error') _refreshMissingMedia();
    _scheduleAuto();
  }

  Future<void> _resolveCurrentPost() async {
    final post = _post;
    _notes = [];
    _notesError = null;
    if (post.isRemoved) return _removedPost(post.id);
    if (!_resolvesMissingMedia || post.viewerURL(quality: _shownQuality) != null) return;
    try {
      final resolved = await _source.details(_server, post);
      if (!mounted || _post.id != post.id) return;
      setState(() {
        _post = resolved;
        final index = _posts.indexWhere((item) => item.id == resolved.id);
        if (index >= 0) _posts[index] = resolved;
        if (_viewerURL == null) _mediaStatus = 'unavailable';
      });
      if (_booru.store.folderIDFor(resolved) case final folder?) _booru.store.saveFavorite(resolved, folderID: folder);
    } on Object catch (error) {
      if (!mounted || _post.id != post.id) return;
      if (error == BooruPostAccessError.removed) return _removedPost(post.id);
      if (error == BooruPostAccessError.goldRequired) return _skipGoldRestricted(post.id);
      setState(() {
        _mediaStatus = 'error';
        _connectionFailure = BooruConnectionMessage.describe(error);
        _connectionFailurePost = post.id;
      });
    }
  }

  /// A failed address can be stale; resolving the post once more may find a new one.
  Future<void> _refreshMissingMedia() async {
    final post = _post;
    if (!_resolvesMissingMedia || _refreshedMediaID == post.id) return;
    _refreshedMediaID = post.id;
    try {
      final resolved = await _source.details(_server, post);
      if (!mounted || _post.id != post.id) return;
      if (resolved.fileURL != post.fileURL || resolved.sampleURL != post.sampleURL) {
        setState(() {
          _post = resolved;
          _mediaStatus = 'loading';
        });
        if (_booru.store.folderIDFor(resolved) case final folder?) _booru.store.saveFavorite(resolved, folderID: folder);
      }
    } on Object catch (error) {
      if (!mounted || _post.id != post.id) return;
      if (error == BooruPostAccessError.removed) return _removedPost(post.id);
      if (error == BooruPostAccessError.goldRequired) return _skipGoldRestricted(post.id);
      // Kept for the failure screen rather than flashed: it only matters if the image fails too.
      setState(() {
        _connectionFailure = BooruConnectionMessage.describe(error);
        _connectionFailurePost = post.id;
      });
    }
  }

  Future<void> _loadNotes() async {
    final key = '${_post.id}:$_retry';
    if (!_active || _loadedNotesKey == key || !(_showNotes || _sheetOpen)) return;
    _loadedNotesKey = key;
    try {
      final notes = await _source.notes(_server, _post.postID);
      if (mounted && '${_post.id}:$_retry' == key) setState(() => _notes = notes);
    } on Object catch (error) {
      if (mounted && '${_post.id}:$_retry' == key) setState(() => _notesError = '$error');
    }
  }

  /// Fetches the next image once this one settles, unless the device is saving power.
  Future<void> _preloadNeighbor() async {
    if (_booru.fixture) return;
    final id = _post.id;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    if (!mounted || _post.id != id || !_mediaActive) return;
    final next = _index + 1;
    if (next >= _posts.length) return;
    var item = _posts[next];
    final host = _booru.server(item.serverID);
    if (host == null) return;
    final quality = _imageQuality;
    if (item.viewerURL(quality: quality) == null && host.engine.usesGelbooruPages) {
      try {
        item = await _source.details(host, item);
        if (!mounted) return;
        final index = _posts.indexWhere((post) => post.id == item.id);
        if (index >= 0) _posts[index] = item;
      } on Object {
        return;
      }
    }
    final url = item.viewerURL(quality: quality);
    if (!item.isVideo && url != null) _booru.viewerImages.prefetch([(url, host)]);
  }

  // MARK: Navigation

  void _move(int delta) {
    if (!_active) return;
    final next = _access.candidate(
      _posts.map((post) => post.id).toList(),
      startingAt: _index + delta,
      direction: delta < 0 ? -1 : 1,
      excluding: _booru.store.confirmedGoldRestrictedIDs,
    );
    if (next == null) {
      if (delta > 0 && widget.loadMore != null && _hasMore) {
        _requestedFromID = _post.id;
        _requestMore();
      } else {
        _requestedFromID = null;
      }
      return;
    }
    _requestedFromID = null;
    _access.moved(delta);
    if (next != _index) _select(next);
  }

  /// How many pictures one tap checks, loading more pages on the way, before it stays put.
  static const shownSearchLimit = 60;

  /// A tap to the next or the previous picture. With a censor window on (it keeps one part and covers the rest), pictures
  /// where that part is not found are passed over both ways, and so are videos and animations, which it covers whole; going
  /// forward, more pages load on the way. A picture that cannot be checked is shown. When none is found the viewer stays
  /// and says so. A new tap replaces a search still going.
  Future<void> _moveToShown(int delta) async {
    final search = ++_shownSearch;
    if (_seekingShown) setState(() => _seekingShown = false);
    final censor = CensorState.shared;
    if (censor == null || !censor.settings.keepsParts || !_active || delta == 0 || _booru.fixture) return _move(delta);
    final settings = censor.settings;
    final direction = delta < 0 ? -1 : 1;
    final startID = _post.id;
    bool current() => mounted && search == _shownSearch && _post.id == startID;
    try {
      var from = _index + direction;
      var checked = 0;
      while (checked < shownSearchLimit) {
        final next = _access.candidate(
          _posts.map((post) => post.id).toList(),
          startingAt: from,
          direction: direction,
          excluding: _booru.store.confirmedGoldRestrictedIDs,
        );
        if (next == null) {
          // The list ends here: going forward, the next page, and on.
          final before = _posts.length;
          if (direction < 0 || widget.loadMore == null || !_hasMore || _loadingMore) break;
          setState(() => _seekingShown = true);
          await _loadMorePosts();
          if (!current() || _posts.length <= before) break;
          continue;
        }
        final item = _posts[next];
        var shows = _cachedShowsKeptPart(item, settings);
        if (shows == null && !(item.isVideo || item.isAnimated)) {
          setState(() => _seekingShown = true);
          _fetchAhead(next, direction);
          shows = await _showsKeptPart(item, settings);
        }
        if (!current()) return;
        if (shows != false) {
          setState(() => _seekingShown = false);
          return _move(next - _index);
        }
        from = next + direction;
        checked++;
      }
      if (!current()) return;
      setState(() => _seekingShown = false);
      _showToast(L10n.text(direction > 0 ? 'No picture ahead shows what the window keeps' : 'No picture before this shows what the window keeps'));
    } finally {
      if (mounted && search == _shownSearch && _seekingShown) setState(() => _seekingShown = false);
    }
  }

  String? _otherURL(BooruPost item) => item.viewerURL(quality: _imageQuality);

  /// What is already known without checking: false for videos and animations, the earlier check's answer otherwise.
  bool? _cachedShowsKeptPart(BooruPost item, CensorSettings settings) {
    if (item.isVideo || item.isAnimated) return false;
    final url = _otherURL(item);
    final host = _booru.server(item.serverID);
    if (url == null || host == null) return null;
    return CensorEngine.shared.kept(imageKey: '${host.id}:$url', settings: settings);
  }

  /// Whether the censor window shows something of this still; null when it cannot be told.
  Future<bool?> _showsKeptPart(BooruPost item, CensorSettings settings) async {
    final url = _otherURL(item);
    final host = _booru.server(item.serverID);
    if (url == null || host == null) return null;
    try {
      final data = _booru.viewerImages.cached(url, host) ?? await _booru.viewerImages.load(url, host);
      await CensorEngine.shared.censored(data, imageKey: '${host.id}:$url', settings: settings);
      return CensorEngine.shared.kept(imageKey: '${host.id}:$url', settings: settings);
    } on Object {
      return null;
    }
  }

  /// Downloads the next few stills in the search's way at once, so each check finds its picture already there.
  void _fetchAhead(int start, int direction) {
    final pending = <(String, BooruServer)>[];
    for (var at = start + direction; at >= 0 && at < _posts.length && pending.length < 4; at += direction) {
      final item = _posts[at];
      if (item.isVideo || item.isAnimated) continue;
      final url = _otherURL(item);
      final host = _booru.server(item.serverID);
      if (url != null && host != null) pending.add((url, host));
    }
    if (pending.isNotEmpty) _booru.viewerImages.prefetch(pending);
  }

  void _select(int index) {
    _recordViewing(_post);
    setState(() {
      _post = _posts[index];
      _original = _imageQuality == BooruImageQuality.original;
      _mediaStatus = 'loading';
      _zoomed = false;
      _notes = [];
      _loadedNotesKey = null;
    });
    _postChanged();
  }

  void _recordViewing(BooruPost post) {
    if (widget.challenge != null) return;
    final dwell = _viewing.finish();
    if (dwell != null) {
      UsageRecorder.shared.add(UsageKind.viewing, UsageArea.image, dwell.seconds);
      _booru.store.recordDwell(dwell, post, widget.discovery);
    }
  }

  void _skipGoldRestricted(String id) {
    if (_exiting || _post.id != id) return;
    _booru.store.recordGoldRestriction(_post);
    _access.restrict(id);
    _requestedFromID = null;
    setState(() => _mediaStatus = 'restricted');
    _continueAfterRestriction();
  }

  void _removedPost(String id) {
    if (_exiting || _post.id != id) return;
    _requestedFromID = null;
    setState(() {
      _mediaStatus = 'removed';
      _notes = [];
      _zoomed = false;
    });
    if (_access.removed(id)) _continueAfterRestriction();
  }

  void _continueAfterRestriction() {
    if (!_active || _loadingMore || _access.pendingID != _post.id) return;
    final destination = _access.destination(
      _posts.map((post) => post.id).toList(),
      current: _index,
      canLoadMore: widget.loadMore != null && _hasMore,
      excluding: _booru.store.confirmedGoldRestrictedIDs,
    );
    switch (destination) {
      case BooruViewerClose():
        _close();
      case BooruViewerLoadMore():
        _requestMore();
      case BooruViewerPost(:final index):
        _access.moved(_access.direction);
        _select(index);
    }
  }

  Future<void> _requestMore() async {
    if (!await _loadMorePosts()) return;
    _completePendingAdvance();
  }

  /// The next page after the posts here; false when none was asked for.
  Future<bool> _loadMorePosts() async {
    final loadMore = widget.loadMore;
    if (loadMore == null || _loadingMore || !_hasMore || !_active) return false;
    setState(() => _loadingMore = true);
    final batch = await loadMore();
    if (!mounted) return false;
    final seen = {for (final post in _posts) post.id};
    setState(() {
      _posts = [..._posts, ...batch.posts.where((post) => seen.add(post.id))];
      _access.recordRemovals(batch.posts);
      _hasMore = batch.hasMore;
      _loadingMore = false;
    });
    if (batch.failure case final failure?) _showToast(failure);
    return true;
  }

  void _completePendingAdvance() {
    if (_access.pendingID == _post.id) return _continueAfterRestriction();
    final requested = _requestedFromID;
    if (requested == null) return;
    if (requested != _post.id) {
      _requestedFromID = null;
      return;
    }
    final next = _access.candidate(
      _posts.map((post) => post.id).toList(),
      startingAt: _index + 1,
      direction: 1,
      excluding: _booru.store.confirmedGoldRestrictedIDs,
    );
    if (next == null) {
      if (!_loadingMore) _requestedFromID = null;
      return;
    }
    _requestedFromID = null;
    _move(next - _index);
  }

  void _close() {
    if (_exiting) return;
    if (_guide.step != null) _finishGuide();
    _exiting = true;
    _recordViewing(_post);
    widget.willClose?.call(_post);
    Navigator.of(context).pop();
  }

  // MARK: Gestures

  void _gesture(BooruMediaGesture gesture) {
    if (_sheetOpen) return;
    switch (gesture) {
      case BooruTap(:final x):
        if (x >= 0.3 && x <= 0.7) {
          _toggleMenu();
        } else if (_tapNavigation) {
          final delta = (x < 0.3 ? -1 : 1) * (_rtl ? -1 : 1);
          // Through a long image a screen at a time in reading order, then on to the next or previous one.
          if (!_longPages.step(delta, start: 0, count: 1)) _moveToShown(delta);
        }
      case BooruSwipe(:final delta):
        if (!_zoomed) _move(delta * (_rtl ? -1 : 1));
      case BooruHold():
        _viewerGesture(ViewerGesture.hold);
      case BooruDoubleTap():
        _viewerGesture(ViewerGesture.doubleTap);
      case BooruTwoFingerTap():
        _viewerGesture(ViewerGesture.twoFingerTap);
      case BooruDetails():
        if (!_zoomed) _openDetails();
      case BooruZoom(:final zoomed):
        if (_zoomed != zoomed) setState(() => _zoomed = zoomed);
        if (zoomed) _viewing.note(TasteViewingAction.zoom);
        _scheduleAuto();
      case BooruVideoMenu():
        _toggleMenu();
    }
  }

  /// A hold, double tap or two-finger tap on an image does what Gestures in the Viewer says.
  void _viewerGesture(ViewerGesture gesture) {
    final action = gesture.action(booru: true);
    if (action != ViewerAction.favorite && action != ViewerAction.none) HapticFeedback.lightImpact();
    switch (action) {
      case ViewerAction.favorite || ViewerAction.bookmark:
        _toggleFavorite();
      case ViewerAction.folder:
        _openFolders();
      case ViewerAction.download:
        _download();
      case ViewerAction.share:
        _share();
      case ViewerAction.details || ViewerAction.previews:
        _openDetails();
      case ViewerAction.menu:
        _toggleMenu();
      case ViewerAction.translate:
        if (_showsTranslationBar || (!_post.isVideo && _viewerURL != null)) _translate();
      case ViewerAction.zoom || ViewerAction.none:
        break;
    }
  }

  void _toggleMenu() {
    setState(() {
      _menuVisible = !_menuVisible;
      if (_menuVisible) _guide.openedMenu();
    });
    _scheduleAuto();
  }

  /// `ReaderExitGesture`: the same pull, motion and thresholds as the comics reader.
  void _exitDrag(double offset, {bool? end, double velocity = 0, double sideways = 0}) {
    if (_zoomed || _sheetOpen) {
      if (_dismiss.isActive) _dismiss.cancel();
      return;
    }
    switch (end) {
      case null:
        if (!_dismiss.isActive) _dismiss.begin(context);
        _dismiss.update(offset);
      case true:
        _dismiss.end(delta: Offset(sideways, offset), velocity: Offset(0, velocity), screenHeight: MediaQuery.sizeOf(context).height, exit: _close);
      case false:
        if (_dismiss.isActive) _dismiss.cancel();
    }
  }

  void _toggleFavorite() {
    final post = _post;
    showWorkSaveFeedback(
      context,
      _booru.toggleFavorite(post, context: widget.discovery),
      bottom: 16 + math.max(MediaQuery.paddingOf(context).bottom, 34),
      pickFolder: (context) => pickBooruFolder(context, booru: _booru, post: post, discovery: widget.discovery),
    );
    setState(() {});
  }

  /// Opens the translation bar with the usual default, or closes it and stops translating.
  Future<void> _translate() async {
    final opening = !_showsTranslationBar;
    setState(() {
      _menuVisible = false;
      _showsTranslationBar = opening;
    });
    // Ask the device about the AI model first, so AI is never picked or offered where it is missing.
    if (opening && !AITranslationModel.checked) {
      await AITranslationModel.check();
      if (!mounted || !_showsTranslationBar) return;
    }
    if (opening && ReaderPreferences.wantsUnavailableAI) {
      _showToast(L10n.text('This device doesn’t have the on-device AI model, so the standard translation is used.'));
    }
    _setTranslationMode(
      !opening
          ? ReaderTranslationMode.off
          : ReaderPreferences.continuousTranslation
          ? ReaderTranslationMode.ai
          : ReaderTranslationMode.standard,
    );
  }

  void _setTranslationMode(ReaderTranslationMode mode) {
    if (mode == _translationMode) return;
    // AI translation sends the page's text to the chat server: asked once.
    if (mode == ReaderTranslationMode.ai && CloudTranslationConsent.needed) {
      showCloudTranslationConsent(context).then((agreed) {
        if (agreed && mounted) _setTranslationMode(ReaderTranslationMode.ai);
      });
      return;
    }
    // AI translation reads images with the comic text models, as in the comics reader: it waits for them.
    if (mode == ReaderTranslationMode.ai && ComicTextPreferences.waits(ai: true, store: ComicTextModelStore.shared)) {
      showComicTextDownloadPrompt(context).then((installed) {
        if (installed && mounted && _showsTranslationBar) _setTranslationMode(ReaderTranslationMode.ai);
      });
      return;
    }
    if (_translation.isOn) _translation.stop();
    if (mode != ReaderTranslationMode.off) {
      // The mode picked becomes what Translate starts next time, as on iOS.
      ReaderPreferences.defaults.set(ReaderPreferences.continuousTranslationKey, mode == ReaderTranslationMode.ai);
      _translation.toggle(ai: mode == ReaderTranslationMode.ai);
      _followTranslation();
    }
    setState(() {});
  }

  /// Translates the post on screen, then the next image.
  void _followTranslation({bool retryCurrent = false}) {
    if (!_translation.isOn) return;
    final index = _index;
    final posts = [_post, if (index + 1 < _posts.length) _posts[index + 1]];
    _translation.followJobs(
      [
        for (final (offset, post) in posts.indexed)
          if (!post.isVideo)
            if (post.viewerURL(quality: _shownQuality) case final url?)
              (
                index: index + offset,
                key: post.id,
                load: () async {
                  final server = _booru.server(post.serverID) ?? _booru.store.servers.first;
                  final data = await _booru.viewerImages.load(url, server);
                  // With Censor on, translation reads the covered image, never the original.
                  final censor = CensorState.shared;
                  if (censor == null || !censor.enabled || post.isAnimated) return data;
                  return CensorEngine.shared.censored(data, imageKey: '${server.id}:$url', settings: censor.settings);
                },
              ),
      ],
      continues: false,
      tags: _post.tags,
      retryCurrent: retryCurrent && !_post.isVideo && _viewerURL != null,
      retryArea: retryCurrent ? _translationViewport.area(_post.id) : null,
    );
  }

  void _translationChanged() {
    if (!mounted) return;
    final message = _translation.message;
    if (message != null) {
      _translation.message = null;
      _showToast(message);
    }
    setState(() {});
  }

  void _showToast(String message) {
    announce(context, message);
    _toastTimer?.cancel();
    setState(() => _toast = message);
    _toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  // MARK: Auto advance and the guide

  void _scheduleAuto() {
    _autoTimer?.cancel();
    if (!_autoAdvance || _guide.step != null || !_active || _menuVisible || _zoomed || !const {'ready', 'ended'}.contains(_mediaStatus)) return;
    final id = _post.id;
    _autoTimer = Timer(Duration(milliseconds: (_autoSeconds.clamp(2, 120) * 1000).round()), () {
      if (!mounted || _post.id != id) return;
      // Through a long image first, waiting again before each step.
      if (_longPages.step(1, start: 0, count: 1)) return _scheduleAuto();
      if (_index < _posts.length - 1 || widget.loadMore != null && _hasMore) {
        _moveToShown(1);
      } else {
        _defaults.set('reader.autoAdvance', false);
      }
    });
  }

  void _maybeStartGuide() {
    if (_helpHidden || _guide.hasStarted || _sheetOpen || _menuVisible) return;
    setState(_guide.start);
  }

  void _advanceGuide() {
    setState(() {
      switch (_guide.step) {
        case ReaderGuideStep.navigation:
          _guide.advance();
          _menuVisible = true;
        case ReaderGuideStep.tools:
          _guide.advance();
          _menuVisible = false;
        case ReaderGuideStep.exit:
          _finishGuide();
        case null:
          break;
      }
    });
    _scheduleAuto();
  }

  void _finishGuide() {
    setState(_guide.finish);
    _defaults.set(ReaderSettingKeys.helpHidden, true);
    _scheduleAuto();
  }

  // MARK: Sheets

  Future<void> _sheet(Widget Function(BuildContext context, ScrollController controller) builder, {bool grabber = true, bool medium = false}) async {
    setState(() => _sheetOpen = true);
    _viewing.pause();
    _autoTimer?.cancel();
    await showAppSheet<void>(context, grabber: grabber, medium: medium, builder: builder);
    if (!mounted) return;
    setState(() {
      _sheetOpen = false;
      if (_pendingGuide) {
        _pendingGuide = false;
        _menuVisible = false;
        _guide.start();
      }
    });
    ReaderScreen.keepAwake(_keepAwake);
    _viewing.resume();
    _scheduleAuto();
  }

  void _openSettings() => _sheet(
    (context, controller) => ReaderSettingsView(
      preferences: _defaults,
      booru: true,
      scrollController: controller,
      onChanged: () => setState(() => _original = _imageQuality == BooruImageQuality.original),
      onShowGuide: () {
        _pendingGuide = true;
        Navigator.of(context).pop();
      },
    ),
  );

  void _openDetails() {
    _loadNotes();
    _sheet(
      (sheetContext, controller) => BooruPostDetails(
        booru: _booru,
        post: _post,
        server: _server,
        notes: _notes,
        notesError: _notesError,
        original: _original,
        scrollController: controller,
        onOriginal: (value) => setState(() => _original = value),
        onResolved: (post) => setState(() {
          _post = post;
          final index = _posts.indexWhere((item) => item.id == post.id);
          if (index >= 0) _posts[index] = post;
        }),
        onRetryNotes: () => setState(() {
          _retry++;
          _loadNotes();
        }),
        onHidden: () {
          Navigator.of(sheetContext).pop();
          _close();
        },
      ),
    );
  }

  void _openNote(BooruNote note) => _sheet((context, controller) => BooruNoteView(note: note, scrollController: controller));

  void _openFolders() =>
      _sheet((context, controller) => BooruFolderPicker(booru: _booru, post: _post, discovery: widget.discovery, scrollController: controller), medium: true);

  /// Starts the download; the quick menu's ring shows it going, in place of the Downloads page.
  void _download() {
    // An image in a folder on this device is already there to download.
    if (_server.isLocalFolder) return;
    _booru.downloads.store.enqueuePost(_post, _server);
    _viewing.note(TasteViewingAction.download);
    _showToast(L10n.text('Downloading'));
  }

  /// Offers to delete this image's download; the viewer goes on showing it from the website.
  Future<void> _confirmDownloadDelete() async {
    final delete = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Delete Download?')),
        content: Text(L10n.text('This removes the downloaded files from this device.')),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete'))),
          CupertinoDialogAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    if (delete != true || !mounted) return;
    _booru.downloads.store.removePost(_post.id);
    _showToast(L10n.text('Download deleted'));
  }

  /// Tapped while it downloads: cancel it, or (when it stopped) start it again.
  Future<void> _confirmDownloadCancel() async {
    final store = _booru.downloads.store;
    final post = _post;
    final stalled = store.isPostStalled(post);
    final choice = await showCupertinoDialog<String>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Cancel Download?')),
        content: Text(L10n.text('The part downloaded so far is deleted.')),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, 'cancel'), child: Text(L10n.text('Cancel Download'))),
          if (stalled) CupertinoDialogAction(onPressed: () => Navigator.pop(context, 'resume'), child: Text(L10n.text('Resume'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('Keep Downloading'))),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'cancel') {
      store.removePost(post.id);
      _showToast(L10n.text('Download canceled'));
    } else if (choice == 'resume') {
      store.resumePost(post);
    }
  }

  Future<void> _share() async {
    _viewing.note(TasteViewingAction.share);
    // A folder's image is shared as the file itself; a website's as its page.
    if (_server.isLocalFolder) return _shareFile();
    if (await AppShare.text(_server.pageURLFor(_post)) && mounted) _showToast(L10n.text('Copied'));
  }

  /// The image of a folder on this device, through the share sheet's own folder (the only one the
  /// phone offers to other apps); a computer saves it where the person chooses.
  Future<void> _shareFile() async {
    try {
      final address = _post.fileURL;
      final file = address == null ? null : await LocalFolders.fileFor(address);
      if (file == null) return;
      final name = Uri.parse(address!).pathSegments.lastOrNull ?? 'image.${_post.fileExtension}';
      final folder = Directory('${(await getApplicationCacheDirectory()).path}/shared');
      await folder.create(recursive: true);
      final copy = await File('${folder.path}/$name').writeAsBytes(await LocalFolders.files.read(file));
      final extension = _post.fileExtension;
      await AppShare.image(copy, title: name, mimeType: extension == 'jpg' ? 'image/jpeg' : 'image/$extension');
    } on Object catch (error) {
      if (mounted) _showToast('$error');
    }
  }

  Future<void> _jump() async {
    final controller = TextEditingController(text: '${_index + 1}');
    setState(() => _sheetOpen = true);
    final number = await showCupertinoDialog<int>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Go to Page')),
        content: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: CupertinoTextField(controller: controller, keyboardType: TextInputType.number, placeholder: L10n.text('Page Number'), autofocus: true),
        ),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(context, int.tryParse(controller.text)), child: Text(L10n.text('Go'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    controller.dispose();
    if (!mounted) return;
    setState(() => _sheetOpen = false);
    if (number != null && number >= 1 && number <= _posts.length) _move(number - 1 - _index);
  }

  // MARK: Layout

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final url = _viewerURL;
    final failed = _removed || const {'error', 'unavailable'}.contains(_mediaStatus) || url == null && !_resolvesMissingMedia;
    final server = _server;
    // A character's task searches again: this picture closes so the new one can open.
    return ChatHandoffCloser(
      child: ViewerKeys(
        move: _move,
        close: _close,
        child: CupertinoTheme(
          data: tegnalTheme(Brightness.dark),
          child: ViewerDismissSurface(
            dismiss: _dismiss,
            child: ColoredBox(
              color: const Color(0xFF000000),
              child: Stack(
                children: [
                  const Positioned.fill(child: ColoredBox(color: Color(0xFF000000))),
                  if (_removed)
                    Positioned.fill(
                      child: BooruMediaFailureView(post: _post, server: server, removed: true, onGesture: _gesture, retry: () {}),
                    )
                  else if (url != null)
                    Positioned.fill(
                      child: Semantics(
                        // Where this image is in the list, and the ways on to the others, which the swipes take.
                        label: L10n.text('%@ of %@', ['${_index + 1}', '${_posts.length}']),
                        // The gestures' actions for TalkBack; on a video only the hold has one.
                        customSemanticsActions: {
                          if (_index < _posts.length - 1 || widget.loadMore != null && _hasMore)
                            CustomSemanticsAction(label: L10n.text('Next')): () => _move(1),
                          if (_index > 0) CustomSemanticsAction(label: L10n.text('Previous')): () => _move(-1),
                          for (final (gesture, action) in ViewerGesture.customActions(booru: true))
                            if (!_post.isVideo || gesture == ViewerGesture.hold) CustomSemanticsAction(label: action.title): () => _viewerGesture(gesture),
                        },
                        child: TranslationViewportScope(
                          viewport: _translationViewport,
                          child: BooruMediaView(
                            key: ValueKey('${server.id}:${_post.id}:$_retry'),
                            booru: _booru,
                            post: _post,
                            server: server,
                            url: url,
                            localVideo: _post.isVideo && !_post.isUgoira ? _booru.downloads.store.downloadedMedia(_post)?.$2 : null,
                            active: _mediaActive && _mediaStatus != 'error',
                            notes: _notes,
                            showNotes: _showNotes,
                            onNote: _openNote,
                            onStatus: (status) => _status(status, _post.id),
                            onGesture: _gesture,
                            onExitDrag: _exitDrag,
                            onGoldRequired: () => _skipGoldRestricted(_post.id),
                            onRemoved: () => _removedPost(_post.id),
                            translation: _translation.balloons(_post.id) ?? const [],
                            translationStyle: _translation.style,
                            longPages: _longPages,
                            rtl: _rtl,
                          ),
                        ),
                      ),
                    ),
                  if (!_removed && (_mediaStatus == 'error' || url == null && !_resolvesMissingMedia || _mediaStatus == 'unavailable'))
                    Positioned.fill(
                      child: BooruMediaFailureView(
                        post: _post,
                        server: server,
                        connection: _connectionFailurePost == _post.id ? _connectionFailure : null,
                        validate: !AppPlatform.hasWebView
                            ? null
                            : () async {
                                await showAppSheet<void>(
                                  context,
                                  builder: (context, controller) =>
                                      BooruValidationView(booru: _booru, server: server, initialURL: server.pageURL(_post.postID)),
                                );
                                if (mounted) _retryMedia();
                              },
                        onGesture: _gesture,
                        retry: _retryMedia,
                      ),
                    ),
                  if (_showsLoading && _active && (_mediaStatus == 'loading' || _loadingMore && _requestedFromID != null))
                    const Positioned.fill(
                      child: IgnorePointer(child: Center(child: BooruLoadingIndicator())),
                    ),
                  if (_dimming > 0)
                    Positioned.fill(
                      child: IgnorePointer(child: ColoredBox(color: Color.fromRGBO(0, 0, 0, _dimming.clamp(0, 0.65)))),
                    ),
                  // `ReaderDismissHandle`: the bar that says the viewer closes downward.
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 6,
                    child: IgnorePointer(
                      child: Center(
                        child: Semantics(
                          label: L10n.text('Swipe down to exit the work'),
                          child: Container(
                            width: 60,
                            height: 4,
                            decoration: const ShapeDecoration(color: Color(0xFF636366), shape: StadiumBorder()),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_translation.isOn && !_menuVisible && !_sheetOpen && !_post.isVideo)
                    Positioned(
                      top: media.padding.top + 8,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: ReaderTranslationRetry(working: _translation.isWorking(_post.id), retry: () => _followTranslation(retryCurrent: true)),
                      ),
                    ),
                  if (_showsTranslationBar && !_menuVisible && !_sheetOpen)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: media.padding.bottom + 44,
                      child: ReaderTranslationModeBar(mode: _translationMode, select: _setTranslationMode),
                    ),
                  if (_seekingShown)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: media.padding.bottom + 96,
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                            decoration: const ShapeDecoration(color: Color(0x99000000), shape: StadiumBorder()),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const CupertinoActivityIndicator(radius: 7, color: Color(0xFFFFFFFF)),
                                const SizedBox(width: 8),
                                Text(
                                  L10n.text('Skipping pictures the window hides'),
                                  style: TegnalType.style(13, weight: FontWeight.w600, color: const Color(0xFFFFFFFF)),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_toast != null)
                    Positioned(
                      top: 16,
                      left: 16,
                      right: 16,
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: const ShapeDecoration(color: Color(0xE6303030), shape: StadiumBorder()),
                            child: Text(
                              _toast!,
                              textAlign: TextAlign.center,
                              style: TegnalType.style(15, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
                            ),
                          ),
                        ),
                      ),
                    ),
                  // A failure screen carries its own actions, so the menu waits for a tap instead of
                  // covering them. Only the menu moves, by its own height.
                  Positioned(
                    left: 10,
                    right: 10,
                    bottom: 10 + media.padding.bottom,
                    child: ViewerMenuReveal(
                      visible: _menuVisible,
                      child: KeyedSubtree(key: const ValueKey('menu'), child: _quickMenu()),
                    ),
                  ),
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 16 + math.max(media.padding.bottom, 34),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!_menuVisible && _pageNumber)
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: const ShapeDecoration(color: Color(0x80000000), shape: StadiumBorder()),
                            child: Text('${_index + 1} / ${_posts.length}', style: TegnalType.style(12, color: const Color(0xFFFFFFFF))),
                          ),
                        if (_bottomMenu && !_menuVisible && !failed) ...[
                          const SizedBox(height: 8),
                          ReaderMenuGlass(
                            child: Padding(padding: const EdgeInsets.all(12), child: _menuActions(compact: true)),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (widget.challenge case final challenge? when !_sheetOpen)
                    Positioned(left: 0, right: 0, top: 0, child: widget.challengeControls ?? ChallengeViewerControls(controller: challenge))
                  else if (!_sheetOpen)
                    // The character playing a task sits on the picture; her bubble talks and marks the task.
                    const Positioned.fill(child: ChatPet(place: ChatPetPlace.viewer)),
                  if (_guide.step case final step? when !_sheetOpen)
                    Positioned.fill(
                      child: ReaderGuideOverlay(
                        step: step,
                        configuration: ReaderGuideConfiguration(booru: true, defaults: _defaults),
                        menuKey: _menuKey,
                        next: _advanceGuide,
                        finish: _finishGuide,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _retryMedia() => setState(() {
    _connectionFailure = null;
    _mediaStatus = 'loading';
    _retry++;
  });

  Widget _quickMenu() {
    final canGoNext = _index < _posts.length - 1 || widget.loadMore != null && _hasMore;
    void close() {
      setState(() => _menuVisible = false);
      _scheduleAuto();
    }

    return ViewerQuickMenuPanel(
      key: _menuKey,
      close: close,
      navigation: ViewerQuickMenuNavigation(
        position: '${_index + 1} / ${_posts.length}',
        previousLabel: L10n.text('Previous'),
        nextLabel: L10n.text('Next'),
        closeLabel: L10n.text('Close Menu'),
        previous: _index == 0 ? null : () => _move(-1),
        next: canGoNext ? () => _move(1) : null,
        jump: _jump,
        close: close,
      ),
      actions: _menuActions(compact: false),
    );
  }

  /// Redrawn as the download moves on, so the ring fills and the icon turns filled when it is done.
  Widget _menuActions({required bool compact}) => ListenableBuilder(
    listenable: _booru.downloads.store,
    builder: (context, _) => _menuActionsNow(compact: compact),
  );

  Widget _menuActionsNow({required bool compact}) {
    final favorite = _booru.store.isFavorite(_post);
    Widget symbol(IconData icon) => Icon(icon, size: 24, color: const Color(0xFFFFFFFF));
    // A downloaded image shows a filled icon; tapping it again offers to delete the download.
    // While it downloads, a ring turns around the icon and fills, in place of the Downloads page.
    final store = _booru.downloads.store;
    final downloaded = store.isPostDownloaded(_post);
    final progress = downloaded ? null : store.postProgress(_post);
    final items = <(String, Widget, VoidCallback?)>[
      // An image in a folder on this device is already there to download.
      if (!_server.isLocalFolder)
        (
          L10n.text(
            downloaded
                ? 'Downloaded'
                : progress != null
                ? 'Downloading'
                : 'Download Work',
          ),
          Icon(
            downloaded
                ? CupertinoIcons.arrow_down_circle_fill
                : progress != null
                ? CupertinoIcons.arrow_down
                : CupertinoIcons.arrow_down_circle,
            size: progress != null && compact ? 13 : 24,
            color: const Color(0xFFFFFFFF),
          ),
          downloaded
              ? _confirmDownloadDelete
              : progress != null
              ? _confirmDownloadCancel
              : _download,
        ),
      (
        WorkSaveResult.actionTitle(saved: favorite, mode: TasteMode.booru),
        favorite ? Icon(CupertinoIcons.heart_fill, size: 24, color: SystemColors.pink.resolveFrom(context)) : symbol(CupertinoIcons.heart),
        _toggleFavorite,
      ),
      (L10n.text('Save to Folder'), symbol(CupertinoIcons.folder), _openFolders),
      // Translation arrives with its own rebuild step.
      if (AppPlatform.hasImageTranslation)
        (
          L10n.text(_showsTranslationBar ? 'Stop Translating' : 'Translate'),
          TranslateSymbol(color: _showsTranslationBar ? TegnalColors.tint.resolveFrom(context) : const Color(0xFFFFFFFF)),
          !_showsTranslationBar && (_post.isVideo || _viewerURL == null) ? null : _translate,
        ),
      (L10n.text('Exit'), const ExitSymbol(color: Color(0xFFFFFFFF)), _close),
      (
        L10n.text('Notes'),
        symbol(_showNotes ? CupertinoIcons.text_bubble_fill : CupertinoIcons.text_bubble),
        () => setState(() => _defaults.set('booru.showNotes', !_showNotes)),
      ),
      (L10n.text('Details'), symbol(CupertinoIcons.info_circle), _openDetails),
      (L10n.text('Share'), symbol(CupertinoIcons.square_arrow_up), _share),
      (L10n.text('More Settings'), symbol(CupertinoIcons.slider_horizontal_3), _openSettings),
    ];
    const white = Color(0xFFFFFFFF);
    if (!compact) {
      return ViewerQuickMenuGrid(
        children: [
          for (final (index, (title, icon, action)) in items.indexed)
            ViewerQuickMenuButton(
              title: title,
              icon: SizedBox(height: 26, child: Center(child: icon)),
              onTap: action,
              progress: index == 0 ? progress : null,
            ),
        ],
      );
    }
    const columns = 4;
    return Column(
      children: [
        for (var row = 0; row < (items.length / columns).ceil(); row++) ...[
          if (row > 0) const SizedBox(height: 21),
          Row(
            children: [
              for (var column = 0; column < columns; column++)
                Expanded(
                  child: row * columns + column >= items.length
                      ? const SizedBox.shrink()
                      : Builder(
                          builder: (context) {
                            final index = row * columns + column;
                            final (title, icon, action) = items[index];
                            return Semantics(
                              button: true,
                              label: title,
                              value: index == 0 && progress != null ? downloadProgressValue(progress) : null,
                              enabled: action != null,
                              excludeSemantics: true,
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: action,
                                child: Opacity(
                                  opacity: action == null ? 0.35 : 1,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(minHeight: 44),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SizedBox(
                                          width: index == 0 && progress != null ? 26 : null,
                                          height: index == 0 && progress != null ? 26 : 24,
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              Center(child: icon),
                                              if (index == 0 && progress != null) DownloadProgressRing(progress: progress, lineWidth: 2.5),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TegnalType.style(9, weight: FontWeight.w500, color: white),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Opens a website or mail link outside the app.
void openExternalLink(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

/// `BooruMediaFailureView`: why the post cannot be shown, with the website link. The edges
/// still take taps and horizontal swipes so the person can move on.
class BooruMediaFailureView extends StatelessWidget {
  const BooruMediaFailureView({
    super.key,
    required this.post,
    required this.server,
    this.removed = false,
    this.connection,
    this.validate,
    required this.onGesture,
    required this.retry,
  });
  final BooruPost post;
  final BooruServer server;
  final bool removed;

  /// Why the server would not answer and what to do about it; shown in place of the general
  /// explanation, so the one thing to do next stays on screen.
  final String? connection;
  final VoidCallback? validate;
  final ValueChanged<BooruMediaGesture> onGesture;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    const white = Color(0xFFFFFFFF);
    const secondary = Color(0x99EBEBF5);
    final media = MediaQuery.of(context);
    final page = server.pageURLFor(post);
    Offset? start;
    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => onGesture(BooruTap(details.localPosition.dx / math.max(1, constraints.maxWidth))),
        onPanStart: (details) => start = details.localPosition,
        onPanEnd: (details) {
          final origin = start;
          if (origin == null) return;
          final delta = details.localPosition - origin;
          if (BooruFailureNavigation.swipe(delta.dx, delta.dy) case final direction?) onGesture(BooruSwipe(direction));
        },
        child: ColoredBox(
          color: const Color(0xE6000000),
          child: Padding(
            padding: EdgeInsets.fromLTRB(44, media.padding.top + 36, 44, 230),
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: ReadableWidth.notice.value),
                  child: connection != null && !removed
                      ? _connectionHelp(context, connection!, page)
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(removed ? CupertinoIcons.trash : CupertinoIcons.exclamationmark_triangle, size: 34, color: white),
                            const SizedBox(height: 16),
                            Text(
                              L10n.text(removed ? 'Deleted Post' : 'Unable to Load'),
                              textAlign: TextAlign.center,
                              style: TegnalType.style(22, weight: FontWeight.w700, color: white),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              L10n.text(
                                removed
                                    ? 'This post was deleted or removed from the website.'
                                    : 'The media could not be loaded or its format is unavailable on this device.',
                              ),
                              textAlign: TextAlign.center,
                              style: TegnalType.style(17, color: secondary),
                            ),
                            const SizedBox(height: 16),
                            GestureDetector(
                              onTap: () => openExternalLink(page),
                              child: Container(
                                height: 50,
                                alignment: Alignment.center,
                                decoration: ShapeDecoration(color: SystemColors.blue.resolveFrom(context), shape: const StadiumBorder()),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(CupertinoIcons.compass, size: 20, color: white),
                                    const SizedBox(width: 8),
                                    Text(
                                      L10n.text('Open on Website'),
                                      style: TegnalType.style(17, weight: FontWeight.w600, color: white),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (!removed) ...[
                              const SizedBox(height: 16),
                              Text(
                                L10n.text('If you can view this post on the website, contact the developer so we can fix it. Include the post link.'),
                                textAlign: TextAlign.center,
                                style: TegnalType.style(16, color: secondary),
                              ),
                              const SizedBox(height: 16),
                              GestureDetector(
                                onTap: () => openExternalLink('https://discord.gg/DFT9Hm66Gz'),
                                child: Text(L10n.text('Official Discord'), style: TegnalType.style(17, color: SystemColors.blue.resolveFrom(context))),
                              ),
                              const SizedBox(height: 16),
                              GestureDetector(
                                onTap: () => openExternalLink(
                                  Uri(
                                    scheme: 'mailto',
                                    path: 'contact@nextline.work',
                                    queryParameters: {'subject': 'TEGNAL: ${L10n.text('Unable to Load')}', 'body': page},
                                  ).toString(),
                                ),
                                child: Text('contact@nextline.work', style: TegnalType.style(16, color: SystemColors.blue.resolveFrom(context))),
                              ),
                              const SizedBox(height: 16),
                              GestureDetector(
                                onTap: retry,
                                child: Container(
                                  height: 34,
                                  padding: const EdgeInsets.symmetric(horizontal: 14),
                                  decoration: ShapeDecoration(color: white.withValues(alpha: 0.15), shape: const StadiumBorder()),
                                  child: Center(
                                    widthFactor: 1,
                                    child: Text(
                                      L10n.text('Try Again'),
                                      style: TegnalType.style(15, weight: FontWeight.w500, color: white),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _connectionHelp(BuildContext context, String message, String page) {
    const white = Color(0xFFFFFFFF);
    const secondary = Color(0x99EBEBF5);
    final blue = SystemColors.blue.resolveFrom(context);
    Widget button(String title, {IconData? icon, required bool prominent, VoidCallback? onTap}) => GestureDetector(
      onTap: onTap,
      child: Container(
        height: 50,
        alignment: Alignment.center,
        decoration: ShapeDecoration(color: prominent ? blue : white.withValues(alpha: 0.15), shape: const StadiumBorder()),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[Icon(icon, size: 20, color: white), const SizedBox(width: 8)],
            Text(
              title,
              style: TegnalType.style(17, weight: FontWeight.w600, color: white),
            ),
          ],
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(CupertinoIcons.wifi_exclamationmark, size: 34, color: white),
        const SizedBox(height: 16),
        Text(
          L10n.text('Unable to Load'),
          textAlign: TextAlign.center,
          style: TegnalType.style(22, weight: FontWeight.w700, color: white),
        ),
        const SizedBox(height: 16),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TegnalType.style(17, color: secondary),
        ),
        const SizedBox(height: 16),
        if (validate != null) ...[
          button(L10n.text('Validate Client'), icon: CupertinoIcons.checkmark_shield, prominent: true, onTap: validate),
          const SizedBox(height: 12),
        ],
        button(L10n.text('Try Again'), prominent: false, onTap: retry),
        const SizedBox(height: 16),
        GestureDetector(
          onTap: () => openExternalLink(page),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(CupertinoIcons.compass, size: 16, color: blue),
              const SizedBox(width: 6),
              Text(L10n.text('Open on Website'), style: TegnalType.style(16, color: blue)),
            ],
          ),
        ),
      ],
    );
  }
}
