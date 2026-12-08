import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/local_folders/local_folders.dart';
import '../../core/booru/booru_models.dart';
import '../../core/chat/chat_client.dart' show ChatRegistration;
import '../../core/chat/chat_store.dart';
import '../../core/chat/cloud_translation.dart';
import '../chat/chat_views.dart' show ChatCodeField;
import 'cloud_translation_view.dart';
import '../../core/content/comic_text_models.dart';
import '../../core/content/content_environment.dart';
import '../../core/content/content_errors.dart';
import '../../core/content/gallery_content.dart';
import '../../core/storage/app_database.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../design/ios_controls.dart';
import '../design/pull_down_menu.dart';
import '../design/glass.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';
import 'comic_text_settings_view.dart';
import 'gallery_detail_view.dart';
import 'image_translation.dart';
import 'page_image_store.dart';
import 'reader_guide_overlay.dart';
import 'reader_long_page.dart';
import 'reader_models.dart';
import 'viewer_dismiss.dart';
import 'reader_pager.dart';
import 'reader_translation.dart';
import '../design/alert_dialog.dart';
import '../../core/taste/taste_models.dart';
import '../../core/taste/taste_library.dart';
import '../../core/taste/taste_viewing.dart';
import 'content_bookmark.dart';
import 'reading_queue_views.dart';
import '../../core/content/reading_queue.dart';
import '../../core/support/store_review.dart';
import 'viewer_quick_menu.dart';
import '../../core/content/recent_works.dart';
import '../../core/downloads/download_store.dart';
import '../../core/storage/folder_rules.dart';
import '../../core/content/site_fallback_content.dart';
import '../../core/content/manga_urls.dart';
import '../../core/support/app_platform.dart';
import '../design/desktop_input.dart';
import '../browser/in_app_manga_browser_view.dart' show shareBrowserAddress;
import '../settings/settings_rows.dart' show SettingsLinkRow, SettingsToggleRow;
import '../booru/booru_post_view.dart' show openExternalLink;
import '../settings/settings_view.dart' show ViewerGestureSettings;
import '../design/announce.dart';
import '../../core/usage/usage_recorder.dart';

/// Opens the reader full screen over everything, as `fullScreenCover` does.
Future<void> openReader(
  BuildContext context, {
  required int galleryID,
  required int initialPage,
  required ContentProviding source,
  required PageImageStore images,
  required ContentEnvironment content,
  required AppDatabase database,
  required Preferences preferences,
  bool savesProgress = true,
  bool resumesProgress = true,
  required Future<void> Function(NativeGallery gallery) bookmark,
  ValueChanged<String>? search,
  void Function(BuildContext context, NativeGallery gallery)? download,
  void Function(BuildContext context, ReadingQueueItem item)? saveQueued,
}) => Navigator.of(context, rootNavigator: true).push<void>(
  ViewerRoute<void>(
    builder: (context) => _ReaderSession(
      initialID: galleryID,
      // `MangaReaderSession`: the reader switches to a work from Up Next in place.
      build: (id, open) {
        // A downloaded work is read from this device, as from Downloads.
        final downloaded = DownloadStore.shared?.readerSource(id, fallback: source);
        return NativeReaderView(
          key: ValueKey(id),
          galleryID: id,
          initialPage: id == galleryID ? initialPage : 1,
          source: downloaded ?? source,
          images: downloaded == null ? images : _downloadedImages(downloaded),
          content: content,
          database: database,
          preferences: preferences,
          savesProgress: savesProgress,
          resumesProgress: id == galleryID && resumesProgress,
          bookmark: bookmark,
          search: search,
          download: download,
          saveQueued: saveQueued,
          openWork: open,
        );
      },
    ),
  ),
);

/// One page store per downloaded work, kept while the reader is rebuilt, reading only its files.
final _downloadedStores = <String, PageImageStore>{};
PageImageStore _downloadedImages(DownloadFirstContent source) {
  _downloadedStores.removeWhere((id, _) => DownloadStore.shared?.items.any((item) => item.id == id) != true);
  return _downloadedStores[source.item.id] ??= PageImageStore(source: source, diskCapacity: 0);
}

class _ReaderSession extends StatefulWidget {
  const _ReaderSession({required this.initialID, required this.build});
  final int initialID;
  final Widget Function(int id, ValueChanged<int> open) build;

  @override
  State<_ReaderSession> createState() => _ReaderSessionState();
}

class _ReaderSessionState extends State<_ReaderSession> {
  late int _id = widget.initialID;

  @override
  Widget build(BuildContext context) => widget.build(_id, (id) => setState(() => _id = id));
}

/// `NativeReaderView`: a work's pages on black, with a quick menu, settings and work information.
class NativeReaderView extends StatefulWidget {
  const NativeReaderView({
    super.key,
    required this.galleryID,
    required this.initialPage,
    required this.source,
    required this.images,
    required this.content,
    required this.database,
    required this.preferences,
    required this.bookmark,
    this.savesProgress = true,
    this.resumesProgress = true,
    this.search,
    this.download,
    this.saveQueued,
    this.openWork,
  });

  final int galleryID;

  /// One-based, like the native reader.
  final int initialPage;
  final ContentProviding source;
  final PageImageStore images;
  final ContentEnvironment content;
  final AppDatabase database;
  final Preferences preferences;
  final bool savesProgress;
  final bool resumesProgress;
  final Future<void> Function(NativeGallery gallery) bookmark;
  final ValueChanged<String>? search;

  /// Queues the work for offline reading; the quick menu's download button shows how far it is.
  final void Function(BuildContext context, NativeGallery gallery)? download;

  /// Switches the reader to another work, as a work from Up Next opens in place.
  final ValueChanged<int>? openWork;

  /// Saves a work in Up Next to the library or takes it out, from the list's bookmark buttons.
  final void Function(BuildContext context, ReadingQueueItem item)? saveQueued;

  @override
  State<NativeReaderView> createState() => _NativeReaderViewState();
}

class _NativeReaderViewState extends State<NativeReaderView> with TickerProviderStateMixin {
  NativeGallery? _gallery;
  late ReaderOpening _opening;
  bool _resumeReady = false;
  int _current = 0;
  String? _error;
  bool _menuVisible = false;
  bool _sheetOpen = false;

  /// The work whose version banner was closed; opening the viewer again shows it again.
  int? _closedVersionBanner;

  /// This work in the preferred language, when the site has it and the banner is on.
  GalleryVersion? _versionSuggestion(NativeGallery gallery) {
    if (!(_defaults.boolean(ReaderPreferences.versionBannerKey) ?? true) || widget.openWork == null || _closedVersionBanner == gallery.id) return null;
    return gallery.suggestedVersion(PreferredWorkLanguage.resolved);
  }

  final _zoomedPages = <int>{};

  /// Long pages in the paged modes, which a tap on the side or auto-advance scrolls through before turning.
  final _longPages = ReaderLongPages();
  String? _toast;
  Timer? _toastTimer;

  /// Translation mode, kept while pages turn.
  late final _translation = ReaderTranslationSession(widget.preferences)..addListener(_translationChanged);
  Timer? _translationScrollTimer;
  final _translationViewport = TranslationViewport();
  List<int> _visibleTranslationSpreads = const [];

  /// In Continuous Scroll, the page at the middle of the screen: the one Retry Translation reads.
  int? _centerPage;

  /// The page Retry Translation reads: in Continuous Scroll the one at the middle of the screen,
  /// not the one whose top edge is still showing.
  int get _retryPage {
    final center = _centerPage, total = _gallery?.pages.length ?? 0;
    return _mode == ReaderMode.continuous.rawValue && center != null && center < total ? center : _current;
  }

  bool _showsTranslationBar = false;

  /// Both AI and standard translation stay on while pages turn; standard skips the AI model's rewrite.
  ReaderTranslationMode get _translationMode =>
      !_translation.isOn ? ReaderTranslationMode.off : (_translation.usesAI ? ReaderTranslationMode.ai : ReaderTranslationMode.standard);

  /// The translation pill shows for a moment after something changes, then fades away.
  Timer? _autoTimer;
  late final _dismiss = ViewerDismiss(vsync: this);
  bool _exiting = false;
  final _guide = ReaderGuideSession();
  bool _pendingGuide = false;
  final _menuKey = GlobalKey();

  /// Loads the pages after the visible spread while reading, as the native reader does.
  final _prefetcher = ReaderPagePrefetcher();
  String? _prefetchKey;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = true;

  /// Reading time and pages for taste learning; fewer than two pages is not a read.
  final _viewing = TasteViewingSession();

  Preferences get _defaults => widget.preferences;
  String get _mode => _defaults.string('reader.mode') ?? ReaderMode.horizontal.rawValue;
  bool get _rtl => _defaults.boolean('reader.rtl') ?? false;

  /// The Pages per View setting; Automatic (0) follows the viewer's shape.
  int get _pagesPreference => _defaults.integerOrNull(ReaderLayout.pagesKey) ?? ReaderLayout.automatic;
  Size _viewerSize = _windowSize();
  String? _shownSpread;

  /// Pages shown side by side right now.
  int get _pagesPerSpread => ReaderLayout.resolved(_pagesPreference, size: _viewerSize, mode: _mode);

  /// The window's size, for the first layout before the reader measures itself.
  static Size _windowSize() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (views.isEmpty) return Size.zero;
    final view = views.first;
    return view.physicalSize / view.devicePixelRatio;
  }

  bool get _bottomMenu => _defaults.boolean('reader.bottomMenu') ?? false;
  bool get _pageNumber => _defaults.boolean('reader.pageNumber') ?? false;
  bool get _keepAwake => _defaults.boolean('reader.keepAwake') ?? true;
  double get _dimming => (_defaults.object('reader.dimming') as num?)?.toDouble() ?? 0;
  bool get _tapNavigation => _defaults.boolean('reader.tapNavigation') ?? true;
  bool get _autoAdvance => _defaults.boolean('reader.autoAdvance') ?? false;
  double get _autoSeconds => (_defaults.object('reader.autoSeconds') as num?)?.toDouble() ?? 10;
  int get _count => readerSpreadCount(_pagesPerSpread);

  /// Two-page spreads with the cover by itself (`ReaderLayout.coverAlone`).
  bool get _coverAlone => ReaderLayout.coverAlone(_defaults.boolean(ReaderLayout.coverKey) ?? true, count: _pagesPerSpread, mode: _mode);

  /// Pages a spread shows by themselves for being wide (`ReaderLayout.widePages`), worked out once per work.
  Set<int> get _widePages {
    final gallery = _gallery;
    if (gallery == null) return const {};
    if (!identical(_wideFor, gallery)) {
      _wideFor = gallery;
      _wideCache = ReaderLayout.widePages(gallery.pages);
    }
    return _wideCache;
  }

  Object? _wideFor;
  Set<int> _wideCache = const {};

  /// Pages the current spread shows: one for the cover alone or a short last spread.
  int get _spreadLength => ReaderLayout.length(_current, count: _pagesPerSpread, total: _gallery?.pages.length ?? 0, coverAlone: _coverAlone, wide: _widePages);
  bool get _zoomed => _zoomedPages.isNotEmpty;
  bool get _active => !_exiting && !_opening.needsConfirmation && !_sheetOpen;
  int get _prefetchCount => _defaults.integerOrNull(ReaderSettingKeys.prefetch) ?? 3;

  /// Follows the visible page; speculation stops while zoomed, behind a sheet or in the background.
  void _syncPrefetch() {
    final gallery = _gallery;
    final allowed =
        gallery != null &&
        _active &&
        _foreground &&
        !_zoomed &&
        _prefetchCount > 0 &&
        _current >= 0 &&
        _current < gallery.pages.length &&
        widget.images.canPrefetch;
    final key = allowed ? '${gallery.id}:$_current:$_pagesPerSpread:$_coverAlone:$_prefetchCount' : null;
    if (key == _prefetchKey) return;
    _prefetchKey = key;
    if (allowed) {
      _prefetcher.update(gallery: gallery, images: widget.images, current: _current, count: _prefetchCount, visibleCount: _pagesPerSpread);
    } else {
      _prefetcher.cancel();
    }
  }

  @override
  void initState() {
    super.initState();
    // The rating prompt waits until this screen closes.
    StoreReview.shared.play(this, true);
    final saved = widget.savesProgress ? _defaults.integer('reader_page_${widget.galleryID}') : 0;
    _opening = ReaderResumeBehavior.stored(_defaults).opening(initial: widget.initialPage, saved: saved, resumesProgress: widget.resumesProgress);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    ReaderScreen.keepAwake(_keepAwake);
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        _foreground = state == AppLifecycleState.resumed;
        _foreground ? _viewing.resume() : _viewing.pause();
        _syncPrefetch();
      },
    );
    _load();
  }

  /// Counts the visible page toward this reading.
  void _showViewingPage() {
    final gallery = _gallery;
    if (gallery == null || gallery.pages.isEmpty) return;
    _viewing.show(_current, isLast: _current + _spreadLength >= gallery.pages.length);
  }

  void _recordViewing() {
    final gallery = _gallery;
    final dwell = _viewing.finish(null, gallery?.pages.length);
    if (gallery == null || dwell == null) return;
    UsageRecorder.shared.read(seconds: dwell.seconds, pages: dwell.pages, finished: dwell.finished);
    try {
      widget.database.recordDwell(dwell, id: gallery.id, tags: gallery.tags, context: DiscoveryContext.unknown, artists: gallery.artists);
    } on Object {
      // Taste learning never interrupts closing the reader.
    }
  }

  @override
  void dispose() {
    _recordViewing();
    StoreReview.shared.play(this, false);
    // Closed, or another work took its place: a work read to the end leaves Up Next now.
    _queue?.left(widget.galleryID);
    _toastTimer?.cancel();
    _lifecycle.dispose();
    _prefetcher.cancel();
    _autoTimer?.cancel();
    _translationScrollTimer?.cancel();
    _translation
      ..removeListener(_translationChanged)
      ..dispose();
    _dismiss.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    ReaderScreen.keepAwake(false);
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      _menuVisible = false;
    });
    try {
      final gallery = _gallery ?? await widget.source.gallery(widget.galleryID);
      if (!mounted) return;
      if (_gallery == null) {
        setState(() {
          _current = ReaderLayout.initialPage(
            _opening.initialPage,
            saved: 0,
            total: gallery.pages.length,
            count: _pagesPerSpread,
            coverAlone: _coverAlone,
            wide: ReaderLayout.widePages(gallery.pages),
          );
          _gallery = gallery;
        });
        _viewing.resume();
        _showViewingPage();
        // Opened straight into the reader, the work information that says so was skipped.
        final source = widget.source;
        final site = source is SiteFallbackContent ? source.servingSite(widget.galleryID) : null;
        if (site != null) _showToast(L10n.text('Opened from %@', [site]));
        // After Continue Reading? is answered, so the page the reader goes to is translated first (iOS waits too).
        if (!_opening.needsConfirmation) unawaited(_showSharedTranslation(gallery));
      }
      if (_opening.needsConfirmation) {
        final first = gallery.pages.firstOrNull;
        if (first != null) {
          try {
            await widget.images.load(first, galleryID: widget.galleryID);
          } on Object {
            // The prompt still appears.
          }
        }
        if (!mounted) return;
        setState(() => _resumeReady = true);
        await _askToResume();
        return;
      }
      _saveProgress();
      if (!(_defaults.boolean(ReaderSettingKeys.helpHidden) ?? false) && !_guide.hasStarted) setState(_guide.start);
      if (widget.savesProgress) {
        widget.database.markOpened(gallery.id);
        _rememberOpened(gallery);
      }
      _scheduleAuto();
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _error = ContentError.message(error);
          _menuVisible = true;
        });
      }
    }
  }

  Future<void> _askToResume() async {
    final continuing = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Continue Reading?')),
        content: Text(L10n.text('Continue from page %@?', ['${_opening.page}'])),
        // Cancel first, as the native alert puts its cancel button on the left.
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Continue Reading'))),
        ],
      ),
    );
    if (!mounted) return;
    final resolved = _opening.resolved(continuing: continuing ?? false);
    setState(() {
      if (_gallery != null) {
        _current = ReaderLayout.initialPage(
          resolved.page,
          saved: 0,
          total: _gallery!.pages.length,
          count: _pagesPerSpread,
          coverAlone: _coverAlone,
          wide: _widePages,
        );
      }
      _opening = resolved;
    });
    _saveProgress();
    _scheduleAuto();
    if (_gallery case final gallery?) unawaited(_showSharedTranslation(gallery));
  }

  void _saveProgress() {
    if (widget.savesProgress && !_opening.needsConfirmation) _defaults.set('reader_page_${widget.galleryID}', _current + 1);
  }

  void _pageChanged(int page) {
    final start = ReaderLayout.start(page, count: _pagesPerSpread, coverAlone: _coverAlone, wide: _widePages);
    if (start == _current) return;
    setState(() {
      _current = start;
      if (_mode != ReaderMode.continuous.rawValue) _zoomedPages.clear();
    });
    _showViewingPage();
    _markReadIfLast();
    _saveProgress();
    _scheduleAuto();
    // Continuous Scroll follows the spreads it reports once it rests.
    if (_mode != ReaderMode.continuous.rawValue) _followTranslation();
  }

  /// Read to the end, a work waiting in Up Next has been read.
  void _markReadIfLast() {
    final gallery = _gallery;
    if (gallery == null || gallery.pages.isEmpty) return;
    if (_current + _spreadLength >= gallery.pages.length) {
      _queue?.finished(gallery.id);
      StoreReview.shared.success('read.${gallery.id}');
    }
  }

  /// Up Next, held here so the work can leave it as the reader closes, when the tree is gone.
  ReadingQueue? _queue;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _queue = ReadingQueueScope.read(context);
  }

  void _setMenu(bool visible) {
    if (_menuVisible == visible) return;
    setState(() => _menuVisible = visible);
    if (visible) _guide.openedMenu();
  }

  void _showQueue() => showAppSheet<void>(
    context,
    grabber: true,
    builder: (sheetContext, controller) => ReadingQueueView(
      queue: ReadingQueueScope.read(context)!,
      scrollController: controller,
      isSaved: (id) => widget.database.getWork(id) != null,
      save: widget.saveQueued,
      read: (id) {
        Navigator.of(sheetContext).pop();
        _openQueued(id);
      },
    ),
  );

  void _openQueued(int id) {
    setState(() => _menuVisible = false);
    if (id == widget.galleryID) return;
    widget.openWork?.call(id);
  }

  /// Puts the work at the top of Recently Opened Works, with its cover once it loads.
  void _rememberOpened(NativeGallery gallery) {
    widget.database.fillPageCount(gallery.id, gallery.displayedPageCount);
    final recents = RecentWorks.shared;
    if (recents == null) return;
    final first = gallery.pages.firstOrNull;
    recents.openedGallery(gallery, site: ComicSites.active, cover: first == null || recents.hasCover(gallery.id) ? null : _coverData(first, gallery.id));
  }

  Future<Uint8List?> _coverData(GalleryPage page, int id) async {
    try {
      return await widget.images.data(page, galleryID: id, thumbnail: true);
    } on Object {
      return null;
    }
  }

  void _move(int delta) {
    final gallery = _gallery;
    if (gallery == null) return;
    _pageChanged(ReaderLayout.next(_current, delta: delta, count: _pagesPerSpread, total: gallery.pages.length, coverAlone: _coverAlone, wide: _widePages));
  }

  void _tapped(double x) {
    if (x >= 0.3 && x <= 0.7) {
      setState(() {
        _menuVisible = !_menuVisible;
        if (_menuVisible) _guide.openedMenu();
      });
      _scheduleAuto();
    } else if (_tapNavigation) {
      _advance((x < 0.3 ? -1 : 1) * (_rtl ? -1 : 1));
    }
  }

  /// A tap on the side: through a long page a screen at a time, then to the next or previous spread.
  void _advance(int delta) {
    if (_stepsThroughPage(delta)) return;
    _move(delta);
  }

  bool _stepsThroughPage(int delta) => _mode != ReaderMode.continuous.rawValue && _longPages.step(delta, start: _current, count: _spreadLength);

  /// Turns pages at the chosen interval, pausing while anything else needs attention.
  void _scheduleAuto() {
    _autoTimer?.cancel();
    final gallery = _gallery;
    if (!_autoAdvance || _guide.step != null || !_active || _menuVisible || _zoomed || gallery == null) return;
    _autoTimer = Timer(Duration(milliseconds: (_autoSeconds.clamp(2, 120) * 1000).round()), () {
      if (!mounted) return;
      // Through a long page first, waiting again before each step.
      if (_stepsThroughPage(1)) return _scheduleAuto();
      final next = ReaderLayout.next(_current, delta: 1, count: _pagesPerSpread, total: gallery.pages.length, coverAlone: _coverAlone, wide: _widePages);
      if (next == _current) {
        _defaults.set('reader.autoAdvance', false);
      } else {
        _pageChanged(next);
      }
    });
  }

  /// A hold, double tap or two-finger tap on a page does what Gestures in the Viewer says.
  void _viewerGesture(ViewerGesture gesture) {
    final action = gesture.action();
    final gallery = _gallery;
    if (action != ViewerAction.bookmark && action != ViewerAction.none) HapticFeedback.lightImpact();
    switch (action) {
      case ViewerAction.bookmark || ViewerAction.favorite:
        _bookmark();
      case ViewerAction.download:
        if (gallery != null && widget.download != null && !_downloaded && !LocalFolders.isWorkID(widget.galleryID)) {
          widget.download!(context, gallery);
          _showToast(L10n.text('Downloading'));
        }
      case ViewerAction.share:
        // A work read from a folder on this device has no address to share.
        final address = LocalFolders.isWorkID(widget.galleryID) ? '' : MangaUrls.galleryUrl(widget.galleryID);
        if (address.isNotEmpty) {
          unawaited(shareBrowserAddress(address).then((copied) => copied && mounted ? _showToast(L10n.text('Copied')) : null));
        }
      case ViewerAction.details || ViewerAction.folder:
        if (gallery != null) _openInformation();
      case ViewerAction.previews:
        if (gallery != null) _openPreviews();
      case ViewerAction.menu:
        _setMenu(!_menuVisible);
        _scheduleAuto();
      case ViewerAction.translate:
        if (gallery != null && AppPlatform.hasImageTranslation) _translate();
      case ViewerAction.zoom || ViewerAction.none:
        break;
    }
  }

  /// Read from this device: opened from Downloads, or a work whose download is complete.
  bool get _downloaded => widget.source is DownloadedContentSource || (DownloadStore.shared?.isDownloaded(widget.galleryID) ?? false);

  /// Offers to delete this work's download. Opened from Downloads, the viewer has nothing left to
  /// show and closes; elsewhere it goes on reading from the website.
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
    DownloadStore.shared?.removeComic(widget.galleryID);
    _showToast(L10n.text('Download deleted'));
    if (widget.source is DownloadedContentSource) _close();
  }

  /// Tapped while it downloads: cancel it, or (when it stopped) start it again.
  Future<void> _confirmDownloadCancel() async {
    final store = DownloadStore.shared;
    if (store == null) return;
    final stalled = store.isComicStalled(widget.galleryID);
    final choice = await showCupertinoDialog<String>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Cancel Download?')),
        content: Text(L10n.text('Pages downloaded so far are deleted.')),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, 'cancel'), child: Text(L10n.text('Cancel Download'))),
          if (stalled) CupertinoDialogAction(onPressed: () => Navigator.pop(context, 'resume'), child: Text(L10n.text('Resume'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('Keep Downloading'))),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'cancel') {
      store.removeComic(widget.galleryID);
      _showToast(L10n.text('Download canceled'));
    } else if (choice == 'resume') {
      store.resumeComic(widget.galleryID);
    }
  }

  Future<void> _bookmark() async {
    final gallery = _gallery;
    if (gallery == null) return;
    await widget.bookmark(gallery);
    // The quick menu shows whether the work is now bookmarked.
    if (mounted) setState(() {});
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

  void _close() {
    if (_exiting) return;
    if (_guide.step != null) _finishGuide();
    _exiting = true;
    Navigator.of(context).pop();
  }

  Future<void> _sheet(Widget Function(BuildContext context, ScrollController controller) builder) async {
    setState(() => _sheetOpen = true);
    _autoTimer?.cancel();
    _viewing.pause();
    await showAppSheet<void>(context, grabber: true, builder: builder);
    if (!mounted) return;
    _viewing.resume();
    setState(() {
      _sheetOpen = false;
      if (_pendingGuide) {
        _pendingGuide = false;
        _menuVisible = false;
        _guide.start();
      }
    });
    ReaderScreen.keepAwake(_keepAwake);
    _scheduleAuto();
  }

  void _openSettings() => _sheet(
    (context, controller) => ReaderSettingsView(
      preferences: _defaults,
      scrollController: controller,
      onChanged: () => setState(() {}),
      onShowGuide: () {
        _pendingGuide = true;
        Navigator.of(context).pop();
      },
    ),
  );

  void _openInformation() {
    final gallery = _gallery;
    if (gallery == null) return;
    _sheet(
      // Like work information over Explore, a swipe to the right closes it.
      (sheetContext, controller) => SheetSwipeBack(
        close: () => Navigator.of(sheetContext).pop(),
        child: ScrollEdgeSheet(
          bar: SheetNavigationBar(
            title: L10n.text('Work Details'),
            trailing: GlassTextButton(label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(sheetContext).pop()),
          ),
          child: GalleryWorkInformation(
            gallery: gallery,
            images: widget.images,
            content: widget.content,
            database: widget.database,
            showsCover: false,
            showsRead: false,
            scrollController: controller,
            topInset: 76,
            actions: GalleryDetailActions(
              read: (page, {required resume}) {
                Navigator.of(sheetContext).pop();
                _pageChanged(page);
              },
              save: (gallery) => widget.bookmark(gallery),
              search: widget.search == null
                  ? null
                  : (text) {
                      Navigator.of(sheetContext).pop();
                      _close();
                      widget.search!(text);
                    },
            ),
          ),
        ),
      ),
    );
  }

  /// Every page of the work at a glance; choosing one turns to it.
  void _openPreviews() {
    final gallery = _gallery;
    if (gallery == null) return;
    _sheet(
      (sheetContext, controller) => ScrollEdgeSheet(
        bar: SheetNavigationBar(
          title: L10n.text('Preview'),
          trailing: GlassTextButton(label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(sheetContext).pop()),
        ),
        child: GalleryAllPagesGrid(
          gallery: gallery,
          images: widget.images,
          content: widget.content,
          current: _current,
          controller: controller,
          topInset: 76,
          select: (page) {
            Navigator.of(sheetContext).pop();
            _pageChanged(page);
          },
        ),
      ),
    );
  }

  Future<void> _jump() async {
    final gallery = _gallery;
    if (gallery == null) return;
    final controller = TextEditingController(text: '${_current + 1}');
    final page = await showCupertinoDialog<int>(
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
    if (page == null || !mounted) return;
    _pageChanged(ReaderLayout.start((page - 1).clamp(0, gallery.pages.length - 1), count: _pagesPerSpread, coverAlone: _coverAlone, wide: _widePages));
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // Turning a tablet or a foldable on its side changes how many pages Automatic shows, and a
    // spread always starts on a page that lines up with it.
    if (media.size.width > 0 && media.size.height > 0) _viewerSize = media.size;
    final spread = '$_pagesPerSpread:$_coverAlone';
    if (_shownSpread != null && _shownSpread != spread) {
      final aligned = ReaderLayout.start(_current, count: _pagesPerSpread, coverAlone: _coverAlone, wide: _widePages);
      if (aligned != _current) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _current = ReaderLayout.start(_current, count: _pagesPerSpread, coverAlone: _coverAlone, wide: _widePages));
        });
      }
    }
    _shownSpread = spread;
    _syncPrefetch();
    final gallery = _gallery;
    return ViewerKeys(
      move: _move,
      close: _close,
      rightToLeft: _rtl,
      child: CupertinoTheme(
        data: tegnalTheme(Brightness.dark),
        child: RawGestureDetector(
          behavior: HitTestBehavior.translucent,
          gestures: _swipes(gallery, media),
          child: ViewerDismissSurface(
            dismiss: _dismiss,
            child: ColoredBox(
              color: const Color(0xFF000000),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: gallery != null && (!_opening.needsConfirmation || _resumeReady)
                        ? TranslationViewportScope(
                            viewport: _translationViewport,
                            child: ReaderTranslationScope(session: _translation, child: _reader(gallery)),
                          )
                        : _error != null
                        ? Center(
                            child: ContentFailure(message: _error!, retry: _load, content: widget.content),
                          )
                        : Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const CupertinoActivityIndicator(color: Color(0xFFFFFFFF)),
                                const SizedBox(height: 8),
                                Text(L10n.text('Loading page'), style: TegnalType.style(15, color: const Color(0xFFFFFFFF))),
                              ],
                            ),
                          ),
                  ),
                  if (_dimming > 0)
                    Positioned.fill(
                      child: IgnorePointer(child: ColoredBox(color: Color.fromRGBO(0, 0, 0, _dimming.clamp(0, 0.65)))),
                    ),
                  // `ReaderDismissHandle`; the pull itself belongs to the whole reader.
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: math.max(44, media.padding.top + 24),
                    child: IgnorePointer(
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Semantics(
                            button: true,
                            label: L10n.text('Swipe down to exit the work'),
                            onTap: _close,
                            child: Container(
                              width: 60,
                              height: 4,
                              decoration: const ShapeDecoration(color: Color(0xFF636366), shape: StadiumBorder()),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Only the menu moves, by its own height, so it visibly rises and falls.
                  Positioned(
                    left: 10,
                    right: 10,
                    bottom: 10 + media.padding.bottom,
                    child: ViewerMenuReveal(
                      visible: _menuVisible || gallery == null,
                      child: Column(
                        key: const ValueKey('menu'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (ReadingQueueScope.of(context) case final queue?)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: ReaderQueueRow(queue: queue, currentID: widget.galleryID, open: _openQueued, showList: _showQueue),
                            ),
                          _quickMenu(gallery),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 16,
                    right: 16,
                    // The native menu sits above the home indicator; immersive Android has no inset there,
                    // so keep the same clearance from the gesture area.
                    bottom: 16 + math.max(media.padding.bottom, 34),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!(_menuVisible || gallery == null) && _pageNumber)
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: const ShapeDecoration(color: Color(0x80000000), shape: StadiumBorder()),
                            child: Text('${_current + 1} / ${gallery.pages.length}', style: TegnalType.style(12, color: const Color(0xFFFFFFFF))),
                          ),
                        // Above the quick menu kept at the bottom, so neither covers the other.
                        if (!_menuVisible && !_sheetOpen && gallery != null)
                          if (_versionSuggestion(gallery) case final version?) ...[
                            const SizedBox(height: 8),
                            ReaderVersionBanner(
                              version: version,
                              open: () => widget.openWork?.call(version.id),
                              close: () => setState(() => _closedVersionBanner = gallery.id),
                            ),
                          ],
                        if (_bottomMenu && !_menuVisible && gallery != null) ...[
                          const SizedBox(height: 8),
                          ReaderMenuGlass(
                            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), child: _menuActions(compact: true)),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (_guide.step case final step? when !_sheetOpen)
                    Positioned.fill(
                      child: ReaderGuideOverlay(
                        step: step,
                        configuration: ReaderGuideConfiguration(booru: false, defaults: _defaults),
                        menuKey: _menuKey,
                        next: _advanceGuide,
                        finish: _finishGuide,
                      ),
                    ),
                  if (_translation.isOn && !_menuVisible && !_sheetOpen && gallery != null && _retryPage < gallery.pages.length)
                    Positioned(
                      top: media.padding.top + 8,
                      left: 0,
                      right: 0,
                      child: Center(child: _translationTopButton(gallery.pages[_retryPage].hash)),
                    ),
                  if (gallery != null && _showsTranslationBar && !_menuVisible && !_sheetOpen)
                    Positioned(
                      left: 12,
                      right: 12,
                      bottom: media.padding.bottom + 44,
                      child: ReaderTranslationModeBar(mode: _translationMode, select: _setTranslationMode),
                    ),
                  if (_toast != null)
                    Positioned(
                      top: media.padding.top + 16,
                      left: 16,
                      right: 16,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: const ShapeDecoration(color: Color(0xE6303030), shape: StadiumBorder()),
                          child: Text(
                            _toast!,
                            style: TegnalType.style(15, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
                          ),
                        ),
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

  /// `ReaderExitGesture` and `ReaderInformationGesture`: pulling down closes the reader from
  /// anywhere when pages turn sideways, or from the top 64 points when they scroll vertically;
  /// swiping up from the bottom quarter opens work information.
  Map<Type, GestureRecognizerFactory> _swipes(NativeGallery? gallery, MediaQueryData media) {
    final bounds = Offset.zero & media.size;
    final mode = _mode;
    return {
      ViewerPullDownRecognizer: GestureRecognizerFactoryWithHandlers<ViewerPullDownRecognizer>(
        () => ViewerPullDownRecognizer(accepts: (point) => false),
        (recognizer) => recognizer
          ..accepts = ((point) =>
              _active &&
              !_zoomed &&
              (mode == ReaderMode.horizontal.rawValue || ReaderDismissal.isInExitZone(point, bounds, safeTop: media.padding.top)) &&
              // A long page away from its top scrolls back up instead.
              !_longPages.holdsSwipe(point, down: true))
          ..onStart = (() => _dismiss.begin(context))
          ..onUpdate = ((delta) => _dismiss.update(delta.dy))
          ..onEnd = ((delta, velocity) => _dismiss.end(delta: delta, velocity: velocity, screenHeight: media.size.height, exit: _close))
          ..onCancel = _dismiss.cancel,
      ),
      ViewerSwipeUpRecognizer: GestureRecognizerFactoryWithHandlers<ViewerSwipeUpRecognizer>(
        () => ViewerSwipeUpRecognizer(accepts: (point) => false),
        (recognizer) => recognizer
          ..accepts = ((point) =>
              gallery != null &&
              _active &&
              !_zoomed &&
              !_menuVisible &&
              ReaderInformationReveal.isEnabled(mode: mode, continuousOptIn: _defaults.boolean(ReaderSettingKeys.continuousPreviewSwipe) ?? false) &&
              ReaderInformationReveal.isInZone(point, bounds) &&
              !_longPages.holdsSwipe(point, down: false))
          ..onEnd = ((delta, velocity) {
            if (ReaderInformationReveal.shouldReveal(delta: delta, velocity: velocity)) _openInformation();
          }),
      ),
    };
  }

  /// Above a translated page a report button (a page is translated once); while only shared translations show, a page
  /// no one translated offers the rest of the work; otherwise Retry Translation.
  Widget _translationTopButton(String hash) {
    if (_translation.hasTranslation(hash)) {
      if (_translation.reportId(hash) == null) return const SizedBox.shrink();
      return ReaderTranslationReportButton(
        reported: _translation.isReported(hash),
        report: (kind) async {
          final outcome = await _translation.report(hash, kind);
          if (!mounted) return;
          _showToast(switch (outcome) {
            ReaderTranslationReportOutcome.translatedAgain => L10n.text('Translated again. Report it again if it’s still wrong.'),
            ReaderTranslationReportOutcome.sent => L10n.text('Thanks. Pages many readers report are translated again.'),
            ReaderTranslationReportOutcome.pagesUsedUp => L10n.text("Thanks. Your AI translation pages are used up, so the page wasn't translated again."),
            ReaderTranslationReportOutcome.failed => L10n.text('The report couldn’t be sent. Try again later.'),
          });
          if (outcome == ReaderTranslationReportOutcome.translatedAgain) _followTranslation();
        },
      );
    }
    return ReaderTranslationRetry(working: _translation.isWorking(hash), retry: () => _followTranslation(retryCurrent: true));
  }

  String get _translationTarget => TranslationLanguage.resolved(TranslationLanguage.preference(_translation.preferences));

  /// This work in the translation language, when the website lists it: translation is not offered, the edition is.
  GalleryVersion? get _translationEdition => _gallery?.editionForTranslationTarget(_translationTarget);

  /// Works whose translation the reader turned off: shared translations do not turn on by themselves again.
  final _declinedAutoTranslation = <int>{};

  Future<void> _showEditionBlock(GalleryVersion edition) async {
    final open = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: Text(L10n.text('This Work Has a %@ Edition', [edition.displayName])),
        content: Text(L10n.text('translation.edition.message')),
        actions: [
          if (widget.openWork != null)
            CupertinoDialogAction(
              key: const ValueKey('reader.translation.edition.open'),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(L10n.text('Open the %@ Edition', [edition.displayName])),
            ),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.of(context).pop(false), child: Text(L10n.text('OK'))),
        ],
      ),
    );
    if (open == true && mounted) widget.openWork?.call(edition.id);
  }

  /// A Japanese work with no edition in the reader's language opens with the translation bar (off). When others
  /// already translated some of its pages, AI translation is also on, without a word: shared pages show at once and cost nothing
  /// (cloud-translation.md). Asking sends only the work's number and language. Without consent to AI translation or
  /// the comic text models only the bar shows, and AI in it asks for them.
  Future<void> _showSharedTranslation(NativeGallery gallery) async {
    final target = _translationTarget;
    if (_translation.isOn || _showsTranslationBar || _declinedAutoTranslation.contains(gallery.id)) return;
    if (!AITranslationModel.server || gallery.language.toLowerCase() != 'japanese') return;
    if (target.toLowerCase().startsWith('ja') || _translationEdition != null) return;
    // Claude AI Translation switched off: the bar is offered, and nothing is asked of the server.
    if (!CloudTranslationSwitch.isOn) {
      setState(() => _showsTranslationBar = true);
      return;
    }
    final shared = await CloudTranslator.shared.sharedPages(
      work: gallery.id,
      target: target,
      source: gallery.language,
      effects: !TranslationStyle.keepsEffects(_translation.preferences),
    );
    if (!mounted || _gallery?.id != gallery.id || _translation.isOn || _showsTranslationBar) return;
    // A Japanese work always offers the bar; it starts by itself only when others already translated some pages.
    setState(() => _showsTranslationBar = true);
    if (shared <= 0) return;
    // Without consent (page text goes to the server) or the comic text models the bar waits: AI in it asks for both.
    if (!CloudTranslationConsent.given || _needsComicTextModels) return;
    _translation.toggle();
    _followTranslation();
  }

  /// Opens the translation bar with the usual default, or closes it and stops translating.
  Future<void> _translate() async {
    final opening = !_showsTranslationBar;
    final edition = opening ? _translationEdition : null;
    if (edition != null) {
      setState(() => _menuVisible = false);
      await _showEditionBlock(edition);
      return;
    }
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
    if (mode == ReaderTranslationMode.off && _gallery != null) _declinedAutoTranslation.add(_gallery!.id);
    final edition = mode == ReaderTranslationMode.off ? null : _translationEdition;
    if (edition != null) {
      _showEditionBlock(edition);
      return;
    }
    // AI translation sends the page's text to the chat server: asked once.
    if (mode == ReaderTranslationMode.ai && CloudTranslationConsent.needed) {
      showCloudTranslationConsent(context).then((agreed) {
        if (agreed && mounted && _showsTranslationBar) _setTranslationMode(ReaderTranslationMode.ai);
      });
      return;
    }
    // AI translation reads every page with the comic text models, so it waits for them.
    if (mode == ReaderTranslationMode.ai && _needsComicTextModels) {
      showComicTextDownloadPrompt(context).then((installed) {
        if (installed && mounted && _showsTranslationBar) _setTranslationMode(ReaderTranslationMode.ai);
      });
      return;
    }
    _translationScrollTimer?.cancel();
    if (_translation.isOn) _translation.stop();
    if (mode != ReaderTranslationMode.off) {
      // The mode picked becomes what Translate starts next time, as on iOS.
      ReaderPreferences.defaults.set(ReaderPreferences.continuousTranslationKey, mode == ReaderTranslationMode.ai);
      _translation.toggle(ai: mode == ReaderTranslationMode.ai);
      _followTranslation();
    }
    setState(() {});
    _scheduleAuto();
  }

  bool get _needsComicTextModels => ComicTextPreferences.waits(ai: true, store: ComicTextModelStore.shared);

  void _followTranslation({bool retryCurrent = false}) {
    final gallery = _gallery;
    if (!_translation.isOn || gallery == null) return;
    final scrolling = _mode == ReaderMode.continuous.rawValue;
    final page = retryCurrent ? _retryPage : _current;
    _translation.follow(
      gallery,
      index: page,
      count: scrolling ? _count : _spreadLength,
      images: widget.images,
      rtl: _rtl,
      retryCurrent: retryCurrent,
      visibleSpreads: scrolling ? _visibleTranslationSpreads : const [],
      continuous: scrolling,
      retryArea: retryCurrent ? _translationViewport.area('${gallery.pages[page].hash}:$page') : null,
    );
  }

  void _scheduleScrollTranslation() {
    _translationScrollTimer?.cancel();
    if (!_translation.isOn) return;
    _translationScrollTimer = Timer(const Duration(milliseconds: 150), () {
      if (_mode == ReaderMode.continuous.rawValue) _followTranslation();
    });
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

  Widget _reader(NativeGallery gallery) {
    void zoomChanged(int index, bool zoomed) {
      setState(() {
        if (_mode == ReaderMode.continuous.rawValue) _zoomedPages.clear();
        if (zoomed) {
          _zoomedPages.add(index);
        } else {
          _zoomedPages.remove(index);
        }
      });
      _scheduleAuto();
    }

    if (_mode == ReaderMode.continuous.rawValue) {
      return ReaderContinuousView(
        key: ValueKey('${gallery.id}:continuous:$_pagesPerSpread'),
        gallery: gallery,
        images: widget.images,
        current: _current,
        onPageChanged: _pageChanged,
        onCenterPageChanged: (page) => setState(() => _centerPage = page),
        onVisibleSpreadsChanged: (spreads) {
          _visibleTranslationSpreads = spreads;
          _scheduleScrollTranslation();
        },
        tap: _tapped,
        gesture: _viewerGesture,
        count: _count,
        rtl: _rtl,
        onZoomChanged: zoomChanged,
        isActive: _active,
        move: _move,
      );
    }
    return ReaderPager(
      key: ValueKey('${gallery.id}:$_mode:$_rtl:$_pagesPerSpread:$_coverAlone'),
      gallery: gallery,
      images: widget.images,
      vertical: _mode == ReaderMode.vertical.rawValue,
      rtl: _rtl,
      current: _current,
      onPageChanged: _pageChanged,
      tap: _tapped,
      gesture: _viewerGesture,
      count: _count,
      coverAlone: _coverAlone,
      wide: _widePages,
      onZoomChanged: zoomChanged,
      isActive: _active,
      move: _move,
      longPages: _longPages,
    );
  }

  Widget _quickMenu(NativeGallery? gallery) {
    final total = gallery?.pages.length ?? 0;
    return ViewerQuickMenuPanel(
      key: _menuKey,
      close: () {
        _setMenu(false);
        _scheduleAuto();
      },
      navigation: ViewerQuickMenuNavigation(
        position: '${_current + 1} / $total',
        previousLabel: L10n.text('Previous Page'),
        nextLabel: L10n.text('Next Page'),
        closeLabel: L10n.text('Close Menu'),
        previous: _current == 0 ? null : () => _move(-1),
        next: _current + _spreadLength >= math.max(1, total) ? null : () => _move(1),
        jump: _jump,
        close: () {
          _setMenu(false);
          _scheduleAuto();
        },
      ),
      actions: _menuActions(compact: false),
    );
  }

  /// Drawn again as a download moves on, so its ring fills without redrawing the pages.
  Widget _menuActions({required bool compact}) {
    final downloads = DownloadStore.shared;
    if (downloads == null) return _menuActionsNow(compact: compact);
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) => _menuActionsNow(compact: compact),
    );
  }

  Widget _menuActionsNow({required bool compact}) {
    final gallery = _gallery;
    final hasGallery = gallery != null;
    // Read each time the menu draws, so a change from the details sheet shows too.
    // A work kept only in Downloads is not bookmarked.
    final saved = gallery != null && widget.database.getWork(gallery.id) != null && !widget.database.isOnlyInDownloads(gallery.id);
    final savedColor = SystemColors.yellow.resolveFrom(context);
    // A downloaded work shows a filled icon; tapping it again offers to delete the download.
    // While it downloads, a ring turns around the icon and fills as pages arrive, in place of the Downloads page.
    final downloaded = _downloaded;
    final progress = downloaded ? null : DownloadStore.shared?.comicProgress(widget.galleryID);
    final items = <(String, Widget Function(Color), VoidCallback?)>[
      // Translation arrives with its own rebuild step.
      // A work read from a folder on this device is already there to download.
      if (!LocalFolders.isWorkID(widget.galleryID))
        (
          L10n.text(
            downloaded
                ? 'Downloaded'
                : progress != null
                ? 'Downloading'
                : 'Download Work',
          ),
          (color) => Icon(
            downloaded
                ? CupertinoIcons.arrow_down_circle_fill
                : progress != null
                ? CupertinoIcons.arrow_down
                : CupertinoIcons.arrow_down_circle,
            size: progress != null && compact ? 13 : 24,
            color: color,
          ),
          !hasGallery
              ? null
              : downloaded
              ? _confirmDownloadDelete
              : progress != null
              ? _confirmDownloadCancel
              : widget.download == null
              ? null
              : () => widget.download!(context, _gallery!),
        ),
      (
        WorkSaveResult.actionTitle(saved: saved, mode: TasteMode.comics),
        (color) => saved ? Icon(CupertinoIcons.bookmark_fill, size: 24, color: savedColor) : Icon(CupertinoIcons.bookmark, size: 24, color: color),
        hasGallery ? _bookmark : null,
      ),
      (L10n.text('Preview'), (color) => Icon(CupertinoIcons.square_grid_2x2, size: 24, color: color), hasGallery ? _openPreviews : null),
      if (AppPlatform.hasImageTranslation)
        (
          L10n.text(_showsTranslationBar ? 'Stop Translating' : 'Translate'),
          (color) => TranslateSymbol(color: _showsTranslationBar ? TegnalColors.tint.resolveFrom(context) : color),
          hasGallery ? _translate : null,
        ),
      (L10n.text('Work Details'), (color) => Icon(CupertinoIcons.info_circle, size: 24, color: color), hasGallery ? _openInformation : null),
      (L10n.text('More Settings'), (color) => Icon(CupertinoIcons.slider_horizontal_3, size: 24, color: color), _openSettings),
    ];
    const white = Color(0xFFFFFFFF);
    if (!compact) {
      return ViewerQuickMenuGrid(
        children: [
          for (final (index, (title, icon, action)) in items.indexed)
            ViewerQuickMenuButton(
              title: title,
              icon: SizedBox(height: 26, child: Center(child: icon(white))),
              onTap: action,
              progress: index == 0 ? progress : null,
            ),
        ],
      );
    }
    const columns = 6;
    return Column(
      children: [
        for (var row = 0; row < items.length / columns; row++) ...[
          if (row > 0) const SizedBox(height: 20),
          Row(
            children: [
              for (final (index, (title, icon, action)) in items.indexed.skip(row * columns).take(columns))
                Expanded(
                  child: Semantics(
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
                                width: 26,
                                height: 26,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Center(child: icon(white)),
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
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// `ReaderMenuGlass`: dark glass tinted 30% black, 24 pt corners, always in dark appearance.
/// The fill is measured from the native menu over a light page and over black.
/// `ReaderVersionBanner`: opens this work in the preferred language from the viewer: a clear
/// glass bar along the bottom that the X closes until the viewer is opened again.
class ReaderVersionBanner extends StatelessWidget {
  const ReaderVersionBanner({super.key, required this.version, required this.open, required this.close});
  final GalleryVersion version;
  final VoidCallback open;
  final VoidCallback close;

  @override
  Widget build(BuildContext context) {
    const white = Color(0xFFFFFFFF);
    return CupertinoTheme(
      data: CupertinoTheme.of(context).copyWith(brightness: Brightness.dark),
      child: Glass.capsule(
        child: SizedBox(
          height: 48,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: open,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 18),
                      child: Row(
                        children: [
                          Icon(Symbols.globe, size: 17, color: white),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              L10n.text('View in %@', [version.displayName]),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TegnalType.style(15, weight: FontWeight.w600, color: white),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Semantics(
                button: true,
                label: L10n.text('Close'),
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: close,
                  child: const SizedBox(width: 48, height: 48, child: Icon(CupertinoIcons.xmark, size: 14, color: white)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ReaderMenuGlass extends StatelessWidget {
  const ReaderMenuGlass({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const shape = RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(24)));
    return ClipPath(
      clipper: const ShapeBorderClipper(shape: shape),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: DecoratedBox(
          decoration: const ShapeDecoration(
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.all(Radius.circular(24)),
              side: BorderSide(color: Color(0x26FFFFFF), width: 0.5),
            ),
            color: Color(0xC0242426),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Keeps the screen on while reading, through the app's own window flag.
abstract final class ReaderScreen {
  static const _channel = MethodChannel('work.nextline.tegnal/screen');
  static Future<void> keepAwake(bool value) async {
    try {
      await _channel.invokeMethod<void>('keepAwake', value);
    } on Object {
      // Tests and platforms without the channel ignore it.
    }
  }
}

/// `ReaderSettingsView` for comics, or with [booru] for the image viewer's own options.
class ReaderSettingsView extends StatefulWidget {
  const ReaderSettingsView({
    super.key,
    required this.preferences,
    this.booru = false,
    this.scrollController,
    this.onChanged,
    this.onShowGuide,
    this.page = false,
  });
  final Preferences preferences;
  final bool booru;

  /// A page of Settings instead of a sheet over the reader.
  final bool page;
  final ScrollController? scrollController;
  final VoidCallback? onChanged;

  /// Inside the reader the guide starts at once; elsewhere it waits for the next work.
  final VoidCallback? onShowGuide;

  @override
  State<ReaderSettingsView> createState() => _ReaderSettingsViewState();
}

class _ReaderSettingsViewState extends State<ReaderSettingsView> {
  Preferences get _defaults => widget.preferences;

  void _set(String key, Object? value) {
    setState(() => _defaults.set(key, value));
    widget.onChanged?.call();
  }

  bool _bool(String key, bool fallback) => _defaults.boolean(key) ?? fallback;

  @override
  Widget build(BuildContext context) {
    final mode = _defaults.string('reader.mode') ?? ReaderMode.horizontal.rawValue;
    final pagesPerSpread = _defaults.integerOrNull(ReaderLayout.pagesKey) ?? ReaderLayout.automatic;
    final resume = _defaults.string('reader.resumeBehavior') ?? ReaderResumeBehavior.ask.rawValue;
    final autoAdvance = _bool('reader.autoAdvance', false);
    final seconds = ((_defaults.object('reader.autoSeconds') as num?)?.toDouble() ?? 10).round();
    final prefetch = _defaults.integerOrNull('reader.prefetch') ?? 3;
    final dimming = (_defaults.object('reader.dimming') as num?)?.toDouble() ?? 0;
    final continuous = mode == ReaderMode.continuous.rawValue;
    final children = <Widget>[
      if (!widget.booru) ...[
        FormSection(
          prominentHeader: true,
          header: Text(L10n.text('Reading Progress')),
          children: [
            _PickerRow<String>(
              title: L10n.text('When Reopening a Work'),
              options: [for (final behavior in ReaderResumeBehavior.values) (behavior.rawValue, behavior.title)],
              selected: resume,
              onSelected: (value) => _set('reader.resumeBehavior', value),
            ),
          ],
        ),
        const SizedBox(height: 26),
      ],
      FormSection(
        prominentHeader: true,
        header: Text(L10n.text('Page Navigation')),
        children: [
          if (!widget.booru) ...[
            _PickerRow<String>(
              title: L10n.text('Reading Mode'),
              options: [for (final value in ReaderMode.values) (value.rawValue, value.title)],
              selected: mode,
              onSelected: (value) => _set('reader.mode', value),
            ),
            if (continuous) ...[
              _ToggleRow(
                title: L10n.text('Swipe Right to Go Back'),
                help: 'In Continuous Scroll, swipe right from the left edge of the safe area to return to the list. Off by default. Swiping elsewhere can still change works if that option is on.',
                value: _bool('reader.continuousBackSwipe', false),
                onChanged: (value) => _set('reader.continuousBackSwipe', value),
              ),
              _ToggleRow(
                title: L10n.text('Swipe Left or Right to Change Works'),
                help: 'Switches between works already loaded in the current list. Turn off to keep horizontal swipes from changing works.',
                value: _bool('reader.continuousWorkSwipe', false),
                onChanged: (value) => _set('reader.continuousWorkSwipe', value),
              ),
              _ToggleRow(
                title: L10n.text('Swipe Up for Work Information'),
                help: 'Swipe up from the bottom of a page to open its work information. Off by default in Continuous Scroll so you can scroll without opening a sheet.',
                value: _bool('reader.continuousPreviewSwipe', false),
                onChanged: (value) => _set('reader.continuousPreviewSwipe', value),
              ),
            ],
            _PickerRow<int>(
              title: L10n.text('Pages per View'),
              help: 'Automatic shows two pages side by side when the screen is wider than it is tall, such as a tablet or foldable on its side, and one page otherwise. Continuous Scroll shows one page per row.',
              options: [
                (ReaderLayout.automatic, L10n.text('Automatic')),
                for (var count = 1; count <= 4; count++) (count, L10n.text('Pages: %@', ['$count'])),
              ],
              selected: pagesPerSpread,
              onSelected: (value) => _set(ReaderLayout.pagesKey, value),
            ),
            if (!continuous && (pagesPerSpread == ReaderLayout.automatic || pagesPerSpread == 2))
              _ToggleRow(
                key: const ValueKey('reader.settings.coverAlone'),
                title: L10n.text('Show the Cover Alone'),
                help: 'When two pages show side by side, the first page shows by itself and the pages after it pair up as in a printed book, so a picture drawn across two facing pages meets in the middle.',
                value: _bool(ReaderLayout.coverKey, true),
                onChanged: (value) => _set(ReaderLayout.coverKey, value),
              ),
          ],
          _ToggleRow(title: L10n.text('Read Right to Left'), value: _bool('reader.rtl', false), onChanged: (value) => _set('reader.rtl', value)),
          _ToggleRow(
            title: L10n.text('Tap the Sides to Turn Pages'),
            value: _bool('reader.tapNavigation', true),
            onChanged: (value) => _set('reader.tapNavigation', value),
          ),
          SettingsLinkRow(
            key: const ValueKey('reader.settings.gestures'),
            title: L10n.text('Gestures in the Viewer'),
            onTap: () async {
              await Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => ViewerGestureSettings(booru: widget.booru)));
              if (mounted) setState(() {});
              widget.onChanged?.call();
            },
          ),
        ],
      ),
      const SizedBox(height: 26),
      if (widget.booru) ...[
        FormSection(
          prominentHeader: true,
          header: Text(L10n.text('Media')),
          children: [
            _ToggleRow(title: L10n.text('Show Notes on Images'), value: _bool('booru.showNotes', true), onChanged: (value) => _set('booru.showNotes', value)),
            _PickerRow<BooruImageQuality>(
              key: const ValueKey('reader.settings.imageQuality'),
              title: L10n.text('Image Quality'),
              help: 'How large each picture loads in the viewer. Automatic shows the website’s viewing-size sample. Low uses smaller copies to save data. High loads a full-size copy where the website keeps one lighter than the original, and Highest always loads full size. Original loads the uploaded file. Larger pictures use more data and take longer to load. Saving and downloading always keep the original.',
              options: [for (final level in BooruImageQuality.values) (level, level.title)],
              selected: BooruImageQuality.stored(_defaults, BooruImageQuality.viewerKey),
              onSelected: (value) => _set(BooruImageQuality.viewerKey, value.rawValue),
            ),
          ],
        ),
        const SizedBox(height: 26),
      ],
      if (!widget.booru || AppPlatform.hasImageTranslation) ...[
        // The translation options live in Settings → Language & Translation (each mode its own); this opens them.
        FormSection(
          prominentHeader: true,
          header: Text(L10n.text('Translation')),
          children: [
            SettingsLinkRow(
              key: const ValueKey('reader.settings.translationSettings'),
              title: L10n.text('Language & Translation Settings'),
              icon: CupertinoIcons.text_bubble,
              onTap: () async {
                await Navigator.of(context).push(
                  CupertinoPageRoute<void>(
                    builder: (_) => TranslationSettingsPage(preferences: _defaults, booru: widget.booru),
                  ),
                );
                if (mounted) setState(() {});
                widget.onChanged?.call();
              },
            ),
          ],
        ),
        const SizedBox(height: 26),
      ],
      FormSection(
        prominentHeader: true,
        header: Text(L10n.text('Display')),
        children: [
          _ToggleRow(
            title: L10n.text('Show Quick Menu at Bottom'),
            help: 'Keeps the viewer’s quick actions visible along the bottom of the screen.',
            value: _bool('reader.bottomMenu', false),
            onChanged: (value) => _set('reader.bottomMenu', value),
          ),
          _ToggleRow(title: L10n.text('Show Page Number'), value: _bool('reader.pageNumber', false), onChanged: (value) => _set('reader.pageNumber', value)),
          if (!widget.booru)
            _ToggleRow(
              title: L10n.text('Preferred Language Version Banner'),
              help: 'When a work also comes in your preferred language, a banner at the bottom of the viewer opens that version. Close it with X; it returns the next time you open the viewer. The preferred language is set in Language settings.',
              value: _bool(ReaderPreferences.versionBannerKey, true),
              onChanged: (value) => _set(ReaderPreferences.versionBannerKey, value),
            ),
          _ToggleRow(
            title: L10n.text('Keep Screen Awake While Reading'),
            value: _bool('reader.keepAwake', true),
            onChanged: (value) => _set('reader.keepAwake', value),
          ),
          FormRow(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(L10n.text('Dim Screen')),
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: TegnalSlider(
                    value: dimming.clamp(0, 0.65),
                    max: 0.65,
                    label: L10n.text('Dim Screen'),
                    onChanged: (value) => _set('reader.dimming', value),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 26),
      FormSection(
        prominentHeader: true,
        header: Text(L10n.text('Auto Advance')),
        children: [
          _ToggleRow(
            title: L10n.text('Auto Advance'),
            help: 'Turns pages at your chosen interval. Pauses while a menu, settings, translation or zoom is open, and stops at the last page.',
            value: autoAdvance,
            onChanged: (value) => _set('reader.autoAdvance', value),
          ),
          // The native stepper keeps its look while auto advance is off; it only stops responding.
          FormRow(
            child: Row(
              children: [
                Expanded(child: Text(L10n.text('Advance every %@ seconds', ['$seconds']))),
                _Stepper(
                  decrement: autoAdvance && seconds > 2 ? () => _set('reader.autoSeconds', (seconds - 1).toDouble()) : null,
                  increment: autoAdvance && seconds < 120 ? () => _set('reader.autoSeconds', (seconds + 1).toDouble()) : null,
                  dimsDisabled: autoAdvance,
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 26),
      if (!widget.booru) ...[
        FormSection(
          prominentHeader: true,
          header: Text(L10n.text('Loading Options')),
          children: [
            _PickerRow<int>(
              title: L10n.text('Prefetch Pages'),
              help: 'Loads upcoming pages in advance so they open faster. Uses extra data and keeps the images in memory only.',
              options: [(0, L10n.text('Off')), (2, L10n.text('2 Pages')), (3, L10n.text('3 Pages')), (5, L10n.text('5 Pages'))],
              selected: prefetch,
              onSelected: (value) => _set('reader.prefetch', value),
            ),
          ],
        ),
        const SizedBox(height: 26),
      ],
      FormSection(
        prominentHeader: true,
        header: Text(L10n.text('Gesture Guide')),
        children: [
          FormRow(
            child: Row(
              children: [
                Flexible(child: Text(L10n.text('Viewer Gestures'))),
                const SizedBox(width: 4),
                FormHelpButton(
                  title: L10n.text('Viewer Gestures'),
                  message: L10n.text(
                    widget.booru
                        ? 'Tap the center for the quick menu, hold to save, and tap the sides or swipe to change images. Double tap or pinch to zoom. Swipe up from the bottom for details, or swipe down at original zoom to close. For videos, tap with two fingers to open the quick menu.'
                        : 'Tap the center for the quick menu, hold to save, and double tap or pinch to zoom. Open Work Information from the quick menu or swipe up from the bottom. In Continuous Scroll, enable that gesture above; drag down from the top handle to close.',
                  ),
                ),
              ],
            ),
          ),
          FormRow(
            onTap: _showGuide,
            child: Text(L10n.text('Reader Guide'), style: TegnalType.style(17, color: TegnalColors.tint.resolveFrom(context))),
          ),
        ],
      ),
      const SizedBox(height: 26),
      FormSection(
        children: [
          FormRow(
            onTap: _confirmReset,
            child: Text(L10n.text('Reset Settings to Defaults'), style: TegnalType.style(17, color: SystemColors.red.resolveFrom(context))),
          ),
        ],
      ),
    ];
    // As the Viewer page of Settings, the same options sit on a pushed page.
    if (widget.page) return SettingsPage(title: L10n.text('Viewer'), children: children);
    return ScrollEdgeSheet(
      bar: SheetNavigationBar(
        title: L10n.text('Viewer Detail Settings'),
        trailing: GlassTextButton(label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(context).pop()),
      ),
      child: ListView(
        controller: widget.scrollController,
        padding: EdgeInsets.only(top: 76 + 4, bottom: 32 + MediaQuery.paddingOf(context).bottom),
        children: children,
      ),
    );
  }

  void _showGuide() {
    if (widget.onShowGuide case final show?) {
      show();
      return;
    }
    _set(ReaderSettingKeys.helpHidden, false);
    showCupertinoDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Reader Guide')),
        content: Text(L10n.text('The guide will appear over the next work you open.')),
        actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('OK')))],
      ),
    );
  }

  Future<void> _confirmReset() async {
    final reset = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Reset Settings to Defaults?')),
        message: Text(L10n.text('Resets this mode’s viewer options. Saved works and reading progress are kept.')),
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Reset')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (reset != true) return;
    setState(() => ReaderPreferenceReset.reset(booru: widget.booru, defaults: _defaults));
    widget.onChanged?.call();
  }
}

/// AI translation at the top of Language & Translation (iOS `CloudTranslationSwitchSection`, 2026-12-06 (e)): the tier's
/// limited-time benefit card, Claude AI Translation (on by default: pages go through TEGNAL's translation server and
/// Claude; off, nothing goes there and the device translates, an own API key still working from this device), the pages
/// left, tiers, the community, and one field for event and tier codes. Pages are never sold; longer explanations sit
/// behind (i).
class CloudTranslationSwitchSection extends StatefulWidget {
  const CloudTranslationSwitchSection({super.key, this.booru = false, this.rowColor, this.onChanged});
  final bool booru;
  final Color? rowColor;
  final VoidCallback? onChanged;

  @override
  State<CloudTranslationSwitchSection> createState() => _CloudTranslationSwitchSectionState();
}

class _CloudTranslationSwitchSectionState extends State<CloudTranslationSwitchSection> {
  ChatStore? _chat;
  ChatRegistration? _redeemed;

  @override
  void initState() {
    super.initState();
    // The pages come from the server, asked only while Claude AI Translation is on.
    if (CloudTranslationSwitch.isOn && AITranslationModel.server) unawaited(CloudTranslator.shared.refresh());
    if (AITranslationModel.server) {
      _chat = ChatStore.shared..addListener(_chatChanged);
      _redeemed = _chat!.redeemed;
    }
  }

  @override
  void dispose() {
    _chat?.removeListener(_chatChanged);
    super.dispose();
  }

  /// A code that worked may have changed the tier or added event pages: ask for the pages again.
  void _chatChanged() {
    final done = _chat?.redeemed;
    if (done == _redeemed) return;
    _redeemed = done;
    if (done != null) unawaited(CloudTranslator.shared.refresh());
  }

  @override
  Widget build(BuildContext context) {
    final enabled = CloudTranslationSwitch.isOn;
    final translator = CloudTranslator.shared;
    return ListenableBuilder(
      listenable: translator,
      builder: (context, _) {
        final server = AITranslationModel.server;
        final serverPages = server && enabled && !translator.usesOwnKey;
        final status = serverPages ? translator.status : null;
        final pages = status == null ? null : translator.pages;
        final rung = status != null && pages != null
            ? status.ranks
                  .where((r) => r.rank == status.rank && r.kind != CloudTranslationRankKind.base && r.kind != CloudTranslationRankKind.review)
                  .firstOrNull
            : null;
        void openRanks() => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => CloudTranslationRanksView(status: status!)));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (rung != null) ...[
              // Tapping the card opens the tiers.
              GestureDetector(
                key: const ValueKey('settings.cloudTranslation.benefit'),
                behavior: HitTestBehavior.opaque,
                onTap: openRanks,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: CloudTranslationBenefitCard(
                    rung: rung,
                    base: status!.ranks.where((r) => r.kind == CloudTranslationRankKind.base).firstOrNull,
                    baseWeekly: pages?.base?.weekly,
                  ),
                ),
              ),
              settingsSectionGap,
            ],
            FormSection(
              prominentHeader: true,
              rowColor: widget.rowColor,
              header: Text(L10n.text('AI Translation')),
              footer: enabled ? Text(L10n.text('cloudTranslation.notForSale')) : null,
              children: [
                SettingsToggleRow(
                  key: const ValueKey('settings.cloudTranslationSwitch'),
                  title: L10n.text('Claude AI Translation'),
                  help: L10n.text('cloudTranslation.switch.footer') + (widget.booru ? '' : ' ${L10n.text('cloudTranslation.switch.footer.explore')}'),
                  icon: CupertinoIcons.sparkles,
                  value: enabled,
                  onChanged: (value) {
                    setState(() => CloudTranslationSwitch.isOn = value);
                    if (value && server) unawaited(translator.refresh());
                    widget.onChanged?.call();
                  },
                ),
                // This device's pages and the reader's own key (which works with Claude AI Translation off too).
                if (server)
                  SettingsLinkRow(
                    key: const ValueKey('reader.settings.cloudTranslation'),
                    title: L10n.text('cloudTranslation.pagesRow'),
                    icon: CupertinoIcons.doc_text_search,
                    value: CloudTranslationSettingsView.summary(translator),
                    onTap: () async {
                      await Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => CloudTranslationSettingsView(translator: translator)));
                      if (mounted) setState(() {});
                    },
                  ),
                if (status != null && status.ranks.length > 1)
                  SettingsLinkRow(
                    key: const ValueKey('settings.cloudTranslation.ranks'),
                    title: L10n.text('cloudTranslation.ranks'),
                    icon: CupertinoIcons.rosette,
                    onTap: openRanks,
                  ),
                if (enabled)
                  SettingsLinkRow(
                    key: const ValueKey('settings.cloudTranslation.community'),
                    title: L10n.text('cloudTranslation.community'),
                    icon: CupertinoIcons.person_2,
                    tinted: true,
                    chevron: false,
                    onTap: () => openExternalLink(CloudTranslationRanksView.discord),
                  ),
              ],
            ),
            if (enabled && _chat != null) ...[
              settingsSectionGap,
              ChatCodeField(chat: _chat!, rowColor: widget.rowColor, hint: L10n.text('cloudTranslation.code.hint')),
            ],
          ],
        );
      },
    );
  }
}

/// The viewers' translation options (iOS `ReaderTranslationSettingsSection`), kept per mode in [preferences]: on the
/// Language & Translation page, which the viewer's settings open.
class ReaderTranslationSettingsSection extends StatefulWidget {
  const ReaderTranslationSettingsSection({super.key, required this.preferences, this.booru = false, this.rowColor, this.onChanged});
  final Preferences preferences;
  final bool booru;
  final Color? rowColor;
  final VoidCallback? onChanged;

  @override
  State<ReaderTranslationSettingsSection> createState() => _ReaderTranslationSettingsSectionState();
}

class _ReaderTranslationSettingsSectionState extends State<ReaderTranslationSettingsSection> {
  Preferences get _defaults => widget.preferences;

  @override
  void initState() {
    super.initState();
    // Whether this device has the model AI translation needs, asked again as it may have arrived.
    AITranslationModel.check().then((_) => mounted ? setState(() {}) : null);
  }

  /// AI translation turns on only where the on-device AI model is; elsewhere it says why.
  Future<void> _setAITranslation(bool on) async {
    if (on && !AITranslationModel.usable) {
      await showCupertinoDialog<void>(
        context: context,
        builder: (context) => TegnalAlertDialog(
          title: Text(L10n.text('AI Translation Not Available')),
          content: Text(
            L10n.text('This device doesn’t have the on-device AI model that AI translation needs. Translate uses the standard on-device translation.'),
          ),
          actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('OK')))],
        ),
      );
      return;
    }
    _set(ReaderPreferences.continuousTranslationKey, on);
  }

  void _set(String key, Object? value) {
    setState(() => _defaults.set(key, value));
    widget.onChanged?.call();
  }

  bool _bool(String key, bool fallback) => _defaults.boolean(key) ?? fallback;

  @override
  Widget build(BuildContext context) {
    return FormSection(
      prominentHeader: true,
      rowColor: widget.rowColor,
      header: Text(L10n.text('Translation')),
      // With Claude translation (AI translation through the chat server) Gemini Nano is only the fallback, so its
      // state is not shown, as on iOS.
      footer: switch (AITranslationModel.cloud ? null : AITranslationModel.note(AITranslationModel.status, checked: AITranslationModel.checked)) {
        final note? => Text(L10n.text(note)),
        null => null,
      },
      children: [
        // Whether Gemini Nano runs here, as Android AICore says, so the AI options read at a glance.
        if (!AITranslationModel.cloud) _AIModelRow(status: AITranslationModel.status, checked: AITranslationModel.checked),
        if (!widget.booru)
          _PickerRow<bool>(
            key: const ValueKey('reader.settings.continuousTranslation'),
            title: L10n.text('Translation Method'),
            help: 'translation.method.help',
            options: [(true, L10n.text('AI Translation')), (false, L10n.text('Standard Translation'))],
            selected: _bool(ReaderPreferences.continuousTranslationKey, true) && AITranslationModel.usable,
            onSelected: _setAITranslation,
          ),
        SettingsLinkRow(
          key: const ValueKey('reader.settings.translationLanguage'),
          title: L10n.text('Translation Language'),
          icon: CupertinoIcons.text_bubble,
          onTap: () async {
            await Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => TranslationLanguagePage(preferences: _defaults)));
            if (mounted) setState(() {});
            widget.onChanged?.call();
          },
        ),
        // The downloadable models that read Japanese comic lettering in place of ML Kit.
        if (ComicTextModelStore.shared case final comicText?)
          ListenableBuilder(
            listenable: comicText,
            builder: (context, _) => SettingsLinkRow(
              key: const ValueKey('reader.settings.comicText'),
              title: L10n.text('Comic Text Recognition'),
              value: ComicTextPreferences.status(installed: comicText.installed != null),
              onTap: () async {
                await Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => const ComicTextSettingsView()));
                if (mounted) setState(() {});
              },
            ),
          ),
        // The standard translation is drawn over the page too, so these apply to both.
        _ToggleRow(
          key: const ValueKey('reader.settings.translationEffects'),
          title: L10n.text('Leave Sound Effects Untranslated'),
          help: 'Sound effects and any line of one to three letters, even in a speech balloon, stay as drawn. Hand-drawn effects are often misread, and translating them shows words that aren’t there.',
          value: _bool(TranslationStyle.effectsKey, true),
          onChanged: (value) => _set(TranslationStyle.effectsKey, value),
        ),
        _PickerRow<TranslationBackground>(
          title: L10n.text('Text Background'),
          help: 'The color behind AI translation’s text. The text turns white on black and black on the others.',
          options: [for (final background in TranslationBackground.values) (background, L10n.text(background.title))],
          selected: TranslationStyle.stored(_defaults).background,
          onSelected: (value) => _set(TranslationStyle.backgroundKey, value.name),
        ),
        FormRow(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(L10n.text('Background Opacity'))),
                  Text(
                    '${(TranslationStyle.stored(_defaults).opacity * 100).round()}%',
                    style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: TegnalSlider(
                  value: TranslationStyle.stored(_defaults).opacity,
                  min: TranslationStyle.minimumOpacity,
                  label: L10n.text('Background Opacity'),
                  onChanged: (value) => _set(TranslationStyle.opacityKey, (value * 20).round() / 20),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// What the viewer's Translation row opens: the translation part of Settings → Language & Translation for this mode
/// (the Claude switch and the viewer's translation options), the same rows and storage as that page.
class TranslationSettingsPage extends StatefulWidget {
  const TranslationSettingsPage({super.key, required this.preferences, this.booru = false});
  final Preferences preferences;
  final bool booru;

  @override
  State<TranslationSettingsPage> createState() => _TranslationSettingsPageState();
}

class _TranslationSettingsPageState extends State<TranslationSettingsPage> {
  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    return SettingsPage(
      title: L10n.text('Language & Translation'),
      children: [
        CloudTranslationSwitchSection(booru: widget.booru, rowColor: row, onChanged: () => setState(() {})),
        settingsSectionGap,
        ReaderTranslationSettingsSection(preferences: widget.preferences, booru: widget.booru, rowColor: row),
      ],
    );
  }
}

/// A form row whose trailing value opens a pull-down menu (`Picker` with the menu style).
class _PickerRow<T> extends StatelessWidget {
  const _PickerRow({super.key, required this.title, required this.options, required this.selected, required this.onSelected, this.help});
  final String title;
  final String? help;
  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final current = options.where((option) => option.$1 == selected).firstOrNull?.$2 ?? '';
    return Builder(
      builder: (context) => FormRow(
        onTap: () async {
          final value = await showPullDownMenu<T>(
            context,
            anchor: anchorRectOf(context),
            items: [for (final (value, label) in options) PullDownMenuItem(value: value, title: label, checked: value == selected)],
          );
          if (value != null) onSelected(value);
        },
        child: Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  Flexible(child: Text(title)),
                  if (help != null) ...[const SizedBox(width: 4), FormHelpButton(title: title, message: L10n.text(help!))],
                ],
              ),
            ),
            // A long choice or Larger Text wraps the value instead of pushing the row off the screen.
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.45),
              child: Text(
                current,
                textAlign: TextAlign.end,
                style: TegnalType.style(17, color: secondary),
              ),
            ),
            const SizedBox(width: 4),
            Icon(CupertinoIcons.chevron_up_chevron_down, size: 15, color: secondary),
          ],
        ),
      ),
    );
  }
}

/// The Translation section's first row: whether Gemini Nano, the on-device AI model, runs on this
/// device, as a title with its state in secondary text, like a `LabeledContent` row.
class _AIModelRow extends StatelessWidget {
  const _AIModelRow({required this.status, required this.checked});
  final String status;
  final bool checked;

  @override
  Widget build(BuildContext context) {
    final title = L10n.text('On-Device AI Model');
    return FormRow(
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(child: Text(title)),
                const SizedBox(width: 4),
                FormHelpButton(
                  title: title,
                  message: L10n.text(
                    'AI translation uses Gemini Nano, which runs on the device through Android AICore. Only some phones have it; others may get it with a system update. Without it, Translate uses the standard on-device translation.',
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            L10n.text(AITranslationModel.label(status, checked: checked)),
            key: const ValueKey('reader.settings.aiModelStatus'),
            style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context)),
          ),
        ],
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({super.key, required this.title, required this.value, required this.onChanged, this.help});
  final String title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? help;

  @override
  Widget build(BuildContext context) => FormRow(
    child: Row(
      children: [
        Expanded(
          child: Row(
            children: [
              Flexible(child: Text(title)),
              if (help != null) ...[const SizedBox(width: 4), FormHelpButton(title: title, message: L10n.text(help!))],
            ],
          ),
        ),
        const SizedBox(width: 8),
        // Native switches sit 2 pt closer to the row's trailing edge than text does.
        Transform.translate(
          offset: const Offset(2, 0),
          child: TegnalSwitch(value: value, onChanged: onChanged),
        ),
      ],
    ),
  );
}

class _Stepper extends StatelessWidget {
  const _Stepper({required this.decrement, required this.increment, this.dimsDisabled = true});
  final VoidCallback? decrement;
  final VoidCallback? increment;
  final bool dimsDisabled;

  static const background = CupertinoDynamicColor.withBrightness(color: Color(0xFFEEEEEF), darkColor: Color(0xFF3B3B3D));

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    // Bold strokes like the native stepper's minus and plus glyphs.
    Widget bar({bool vertical = false}) => Container(
      width: vertical ? 2.4 : 13,
      height: vertical ? 13 : 2.4,
      decoration: ShapeDecoration(color: label, shape: const StadiumBorder()),
    );
    Widget half(Widget glyph, VoidCallback? onTap) => GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap == null
          ? null
          : () {
              HapticFeedback.selectionClick();
              onTap();
            },
      child: SizedBox(
        width: 46,
        height: 32,
        child: Opacity(
          opacity: onTap == null && dimsDisabled ? 0.3 : 1,
          child: Center(child: glyph),
        ),
      ),
    );
    // Assistive technologies adjust it as one control, as they do the native stepper.
    return Semantics(
      onIncrease: increment,
      onDecrease: decrement,
      child: ExcludeSemantics(
        child: Container(
          decoration: ShapeDecoration(color: background.resolveFrom(context), shape: const StadiumBorder()),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              half(bar(), decrement),
              Container(width: 0.7, height: 24, color: TegnalColors.secondaryLabel.resolveFrom(context).withValues(alpha: 0.5)),
              half(Stack(alignment: Alignment.center, children: [bar(), bar(vertical: true)]), increment),
            ],
          ),
        ),
      ),
    );
  }
}
