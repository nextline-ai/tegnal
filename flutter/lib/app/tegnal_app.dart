import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../core/addons/addon_models.dart';
import '../core/local_folders/local_folders.dart' show LocalFolderKind, LocalFolders;
import '../core/usage/usage_ledger.dart';
import '../core/usage/usage_recorder.dart';
import 'app_notice.dart';
import '../core/addons/addon_store.dart';
import '../core/booru/booru_account.dart';
import '../core/booru/booru_client.dart';
import '../core/booru/booru_image_cache.dart';
import '../core/backup/automatic_backups.dart';
import '../core/backup/backup_vault.dart';
import '../core/backup/update_backup.dart';
import '../core/booru/booru_store.dart';
import '../core/content/content_environment.dart';
import '../core/content/site_favorites_sync.dart';
import '../core/content/cover_queue.dart';
import '../core/downloads/download_store.dart';
import '../core/support/mode_settings.dart';
import '../core/taste/taste_controller.dart';
import '../core/content/manga_urls.dart';
import '../core/storage/folder_rules.dart';
import '../core/taste/taste_store.dart';
import '../core/sync/library_drive_sync.dart';
import '../core/sync/taste_drive_sync.dart';
import '../core/storage/app_database.dart';
import '../core/lab/lab_app_icon.dart';
import '../core/lab/lab_sheet_alerts.dart';
import '../core/support/l10n.dart';
import '../core/support/preferences.dart';
import '../core/taste/taste_models.dart';
import '../presentation/booru/booru_common.dart';
import '../core/chat/chat_fixture.dart';
import '../core/chat/chat_store.dart';
import '../presentation/chat/chat_area_views.dart' show openChatArea;
import '../presentation/chat/chat_pet_view.dart';
import '../presentation/browser/in_app_manga_browser_view.dart';
import '../presentation/imports/import_views.dart';
import '../presentation/settings/drive_invitation.dart';
import '../presentation/settings/drive_suggestion.dart';
import '../presentation/settings/library_sync_hold_alert.dart';
import '../presentation/taste/taste_context.dart';
import '../presentation/taste/taste_dashboard.dart';
import '../presentation/taste/taste_settings_view.dart';
import '../presentation/usage/usage_dashboard.dart';
import '../presentation/taste/recap/recap_banner.dart';
import '../presentation/taste/recap/recap_home_view.dart';
import '../presentation/booru/booru_root.dart';
import '../presentation/video/video_root.dart';
import '../presentation/booru/booru_settings_views.dart';
import '../presentation/content/content_bookmark.dart';
import '../presentation/content/content_routes.dart';
import '../presentation/content/explore_view.dart';
import '../presentation/content/page_image_store.dart';
import '../presentation/design/tegnal_theme.dart';
import '../presentation/navigation/app_header.dart';
import '../presentation/library/collections_view.dart';
import '../presentation/library/folders_view.dart';
import '../presentation/library/library_routes.dart';
import '../presentation/navigation/app_state.dart';
import '../presentation/navigation/root_tab_view.dart';
import '../presentation/navigation/tab_navigator.dart';
import '../presentation/settings/addons_view.dart';
import '../presentation/settings/backup_reminder.dart';
import '../presentation/settings/site_favorites_setup_sheet.dart';
import '../presentation/booru/booru_folder_style.dart';
import '../presentation/settings/cover_fill_warning.dart';
import '../presentation/settings/discord_invitation_banner.dart';
import '../presentation/settings/downloads_view.dart';
import '../presentation/settings/drive_sync_section.dart';
import '../presentation/settings/automatic_backups_view.dart';
import '../presentation/settings/library_management_view.dart';
import '../presentation/settings/settings_view.dart';
import '../core/lab/learning_courses.dart';
import '../core/lab/member_since.dart';
import '../presentation/lab/lab_root.dart';
import '../presentation/study_mode/study_kit.dart';
import '../presentation/study_mode/study_mode_root.dart';
import '../presentation/settings/site_account_section.dart';
import '../presentation/onboarding/onboarding_view.dart';
import '../presentation/settings/website_setup.dart';
import '../core/content/reading_queue.dart';
import '../core/support/store_review.dart';
import '../presentation/design/app_sheet.dart';
import '../presentation/works/comics_tag_row.dart';
import '../presentation/settings/settings_home.dart';
import '../presentation/content/reading_queue_views.dart';
import '../core/content/recent_works.dart';
import '../core/support/app_platform.dart';
import '../presentation/design/desktop_input.dart';
import '../presentation/home/home_root_view.dart';
import '../presentation/home/home_stage.dart';
import '../presentation/navigation/app_commands.dart';
import 'app_lock.dart';
import 'localization.dart';
import '../presentation/settings/settings_split.dart';

/// Everything the root screens share, created once at launch.
class AppServices {
  AppServices({
    required this.preferences,
    required this.database,
    required this.booru,
    required this.content,
    required this.downloadsDirectory,
    this.downloadsFilesRoot,
    required this.syncDirectory,
    required this.booruSource,
    required this.booruThumbnails,
    required this.booruViewerImages,
    this.booruDownloads,
    this.version = '',
    this.isTesting = false,
    this.showsOnboarding = false,
    this.backupSetup,
  }) : images = PageImageStore(source: content.source) {
    // Fixture runs and tests never fill covers from the network, as in the native app.
    coverQueue = isTesting
        ? CoverQueue.disabled(database: database, source: content.source)
        : CoverQueue(
            database: database,
            source: content.source,
            thumbnailData: (page, id) => images.data(page, galleryID: id, thumbnail: true),
            isSiteVerified: () => content.isSiteVerified,
          );
    bookmarks = BookmarkSession(database: database, content: content, isTesting: isTesting, startCoverQueue: coverQueue.start);
    favorites = SiteFavoritesSync(database: database, content: content, startCoverQueue: coverQueue.start);
    if (!isTesting) SiteFavoritesSync.shared = favorites;
    booruAccounts = BooruAccountSync(store: booru, accounts: BooruAccounts(preferences.booruDefaults));
    if (!isTesting) BooruAccountSync.shared = booruAccounts;
    downloads = DownloadStore(directory: downloadsDirectory, filesRoot: downloadsFilesRoot, manga: content.source, booru: booruDownloads);
    if (!isTesting) DownloadStore.shared = downloads;
    if (!isTesting) _connectDownloadsFolder();
    sync = LibraryDriveSync(
      // Without Google's mobile sign-in the backend stays unconfigured and sync never starts.
      backend: GoogleDriveBackend(),
      database: database,
      booru: booru,
      defaults: preferences.defaults,
      booruDefaults: preferences.booruDefaults,
      directory: syncDirectory,
      onApplied: () {
        content.reloadSyncedPreferences();
        recentWorks.reload();
        recentImages.reload();
        coverQueue.start();
      },
    );
    // The launch before this one restored a backup: the same signal the file restore raises.
    if (preferences.defaults.object(LibraryDriveSync.replacedKey) != null) sync.libraryRestored();
    invitation = DiscordInvitation(preferences.defaults);
    taste = TasteController(
      library: database,
      images: booru,
      content: content,
      booruSource: booruSource,
      comicSource: content.source,
      // Taste analysis syncs through the same Google Drive account, after each library pass.
      syncFolder: isTesting || !sync.isConfigured ? null : DriveTasteFolder.library(sync),
    );
    if (!isTesting) sync.afterSync = taste.synchronize;
  }

  /// Keeps the Downloads folder in step with downloads: a finished download saved nowhere goes in,
  /// a deleted download comes out, and a work deleted from Downloads takes its download along.
  /// Downloads finished before the folder existed are brought in once.
  void _connectDownloadsFolder() {
    downloads.comicDownloaded = (gallery) {
      try {
        if (database.saveToDownloads(gallery, site: ComicSites.active)) coverQueue.start();
      } on Object {
        // The download stays on the device; Saved just does not show it.
      }
    };
    downloads.comicDeleted = (id) {
      try {
        database.leaveDownloads(id);
      } on Object {
        // Left as it was.
      }
    };
    DownloadedWorks.deleted = (ids) {
      for (final id in ids) {
        downloads.removeComic(id);
      }
    };
    _connectImageDownloadsFolder();
    const adopted = 'library.downloadsFolderAdopted';
    if (preferences.defaults.boolean(adopted) == true) return;
    // After the pages on disk are checked, so a download missing pages is not taken for finished.
    downloads.filesChecked.then((_) {
      var added = false;
      for (final item in [...downloads.items]) {
        final gallery = item.gallery;
        if (item.mode != WorkDownloadMode.manga || item.status != WorkDownloadStatus.completed || gallery == null) continue;
        if (!downloads.isDownloaded(gallery.id)) continue;
        try {
          added = database.saveToDownloads(gallery, site: ComicSites.active) || added;
        } on Object {
          // That one stays out of Downloads; it can still be bookmarked by hand.
        }
      }
      preferences.defaults.set(adopted, true);
      if (added) coverQueue.start();
    });
  }

  /// The same for image mode: a finished image download saved nowhere is kept in the global
  /// Downloads folder of image Saved, and an image deleted there takes its download along.
  void _connectImageDownloadsFolder() {
    downloads.postDownloaded = (post) {
      try {
        booru.saveToDownloads(post);
      } on Object {
        // The download stays on the device; Saved just does not show it.
      }
    };
    downloads.postDeleted = (post) {
      try {
        booru.leaveDownloads(post);
      } on Object {
        // Left as it was.
      }
    };
    DownloadedPosts.deleted = (ids) {
      for (final id in ids) {
        downloads.removePost(id);
      }
    };
    const adopted = 'library.imageDownloadsFolderAdopted';
    if (preferences.defaults.boolean(adopted) == true) return;
    downloads.filesChecked.then((_) {
      for (final item in [...downloads.downloadedPosts.values]) {
        try {
          booru.saveToDownloads(item.post!);
        } on Object {
          // That one stays out of Downloads; it can still be saved by hand.
        }
      }
      preferences.defaults.set(adopted, true);
    });
  }

  final AppPreferences preferences;
  final AppDatabase database;
  final BooruStore booru;
  final ContentEnvironment content;
  final PageImageStore images;
  final bool isTesting;

  /// Fixture runs: show the first-run onboarding at launch (`TEGNAL_FIXTURE=onboarding`).
  final bool showsOnboarding;

  /// Image mode's posts, previews and viewer media, and how its downloads fetch files.
  final BooruProviding booruSource;
  final BooruImageCache booruThumbnails;
  final BooruImageCache booruViewerImages;
  final BooruMediaDownloading? booruDownloads;

  /// The installed version name shown in Settings.
  final String version;
  final Directory downloadsDirectory;

  /// The device folder the Files app shows, where downloads go unless a folder is picked.
  final Directory? downloadsFilesRoot;

  /// Kept out of device backups, so a restored phone starts its own sync baseline.
  final Directory syncDirectory;
  late final CoverQueue coverQueue;

  /// Keeps each signed-in website's favorites and the folder named after it the same.
  late final SiteFavoritesSync favorites;

  /// Each image server's signed-in account and its favorites sync.
  late final BooruAccountSync booruAccounts;
  late final BookmarkSession bookmarks;
  late final DownloadStore downloads;
  late final LibraryDriveSync sync;

  /// The folders and store the backup engine works in; null for tests and fixture runs, which use a throwaway setup.
  final BackupSetup? backupSetup;

  /// Automatic backups: the list, Back Up Now, restore, export and import.
  late final AutomaticBackups backups = AutomaticBackups(
    setup: backupSetup ?? BackupSetup.isolated(),
    databases: () => OpenDatabases(memo: database.dbWriter, booru: booru.database),
    drive: isTesting ? null : DriveBackupVault(backend: sync.backend, isSignedIn: () => sync.account != null),
    flushPreferences: preferences.flush,
  );
  late final DiscordInvitation invitation;

  /// Taste analysis, recommendations and recaps for both libraries.
  late final TasteController taste;

  /// Up Next for comics.
  late final ReadingQueue readingQueue = ReadingQueue(preferences.defaults)
    // Putting a comic in Up Next is interest in it; reading or saving it later counts more.
    ..onAdd = (added) {
      final gallery = content.source.cachedGallery(added.id);
      final artists = gallery?.artists ?? added.artists.split(',').map((name) => name.trim()).where((name) => name.isNotEmpty).toList();
      final item = TasteItem(
        source: MangaUrls.source,
        id: added.id,
        tags: gallery?.tags ?? const [],
        credits: TasteItem.creditsOf(artists: artists),
      );
      try {
        taste.store(TasteMode.comics).recordSignal(TasteSignal.queued, item);
      } on Object {
        // Taste analysis is optional; Up Next keeps the work either way.
      }
    }
    // A lost cover comes back from the saved work's thumbnail when it is in the library,
    ..libraryCover = ((id) async {
      final work = database.getWork(id);
      final path = work?.thumbStatus == 'ready' ? work?.thumbPath : null;
      if (path == null) return null;
      final file = File(path);
      return file.existsSync() ? file.readAsBytes() : null;
    })
    // or else from the work's website: its first page's thumbnail, as covers are filled elsewhere.
    ..websiteCover = ((id) async {
      if (isTesting) return null;
      final gallery = await content.source.preview(id);
      if (gallery.pages.isEmpty) return null;
      return images.data(gallery.pages.first, galleryID: id, thumbnail: true);
    });

  /// Comics opened in the viewer lately; the reader adds to it wherever it opens.
  late final RecentWorks recentWorks = RecentWorks.shared = RecentWorks(preferences.defaults)
    // A cover the system cleared from the cache comes back from the work's website.
    ..websiteCover = ((id) async {
      if (isTesting) return null;
      final gallery = await content.source.preview(id);
      if (gallery.pages.isEmpty) return null;
      return images.data(gallery.pages.first, galleryID: id, thumbnail: true);
    });

  /// Images opened in image mode's viewer lately.
  late final RecentImages recentImages = RecentImages.shared = RecentImages(preferences.booruDefaults);
}

class TegnalApp extends StatefulWidget {
  const TegnalApp({super.key, required this.services, this.initialTab = AppTab.folders, this.initialMode = AppMode.manga, this.homeFreeze = ''});
  final AppServices services;
  final AppTab initialTab;
  final AppMode initialMode;

  /// `TEGNAL_HOME` for screenshots of the home scene; see `main.dart`.
  final String homeFreeze;

  @override
  State<TegnalApp> createState() => _TegnalAppState();
}

class _TegnalAppState extends State<TegnalApp> {
  late final AppState _state = AppState(mode: widget.initialMode, tab: widget.initialTab);

  /// The app's own navigator, so a pending restore's cover can be pushed above every screen.
  final _navigatorKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    AddonRuntime.shared.displayedMode = AddonMode.fromApp(_state.mode);
    _state.addListener(_modeChanged);
  }

  @override
  void dispose() {
    _state.removeListener(_modeChanged);
    super.dispose();
  }

  /// Tag names in taste and recap texts come from the add-ons of the mode on screen.
  void _modeChanged() => AddonRuntime.shared.displayedMode = AddonMode.fromApp(_state.mode);

  /// `AppTheme`: each library keeps its own setting, dark unless changed.
  Brightness? _brightness() {
    final defaults = widget.services.preferences.defaults;
    final theme = switch (_state.mode) {
      AppMode.manga => defaults.string('app_theme'),
      AppMode.booru => defaults.string('booru.app_theme'),
      AppMode.video => AppTheme.storedVideoValue(defaults),
    };
    return switch (theme ?? 'dark') {
      'light' => Brightness.light,
      'system' => null,
      _ => Brightness.dark,
    };
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _state,
      builder: (context, _) {
        final brightness = _brightness() ?? MediaQuery.platformBrightnessOf(context);
        return CupertinoApp(
          title: 'TEGNAL',
          navigatorKey: _navigatorKey,
          debugShowCheckedModeBanner: false,
          scrollBehavior: const TegnalScrollBehavior(),
          locale: Locale(L10n.language),
          supportedLocales: appLocales,
          localizationsDelegates: appLocalizationsDelegates,
          theme: tegnalTheme(brightness),
          // Keyboard commands (Ctrl+, Ctrl+1–4, Ctrl+Alt+1–3, Ctrl+Alt+L, Ctrl+F) reach every screen and sheet.
          builder: (context, child) => AppCommandKeys(
            state: _state,
            child: ReadingQueueScope(
              queue: widget.services.readingQueue,
              child: AppLockGate(
                child: AppNoticeGate(
                  child: PendingRestoreGate(backups: widget.services.backups, navigatorKey: _navigatorKey, child: child!),
                ),
              ),
            ),
          ),
          home: _Root(state: _state, services: widget.services, homeFreeze: widget.homeFreeze),
        );
      },
    );
  }
}

class _Root extends StatefulWidget {
  const _Root({required this.state, required this.services, this.homeFreeze = ''});
  final AppState state;
  final AppServices services;
  final String homeFreeze;

  @override
  State<_Root> createState() => _RootState();
}

class _RootState extends State<_Root> {
  AppServices get services => widget.services;
  AppState get state => widget.state;

  late final _contentRoutes = ContentRoutes(
    state: state,
    content: services.content,
    database: services.database,
    images: services.images,
    preferences: services.preferences.defaults,
    bookmarks: services.bookmarks,
    downloads: _downloads,
  );
  late final LibraryRoutes _library = LibraryRoutes(
    state: state,
    database: services.database,
    content: services.content,
    contentRoutes: _contentRoutes,
    startCoverQueue: services.coverQueue.start,
    refresh: () async {
      await Future.wait([services.favorites.refresh(), if (AppPlatform.hasDriveSync) services.sync.synchronize()]);
      _library.notifyChanged();
    },
  );

  /// The chatbots' store once it is made: a character's task switches to Image Mode and opens her conversation over the app.
  ChatStore? _chat;
  int? _presented;

  void _chatAppeared() {
    final store = ChatStore.live.value;
    if (store == _chat) return;
    _chat?.removeListener(_chatChanged);
    _chat = store;
    _presented = store?.presentation?.id;
    if (store == null) return;
    store.playInImageMode = () {
      state.mode = AppMode.booru;
      state.tab = AppTab.works;
    };
    store.addListener(_chatChanged);
  }

  void _chatChanged() {
    final presentation = _chat?.presentation;
    if (presentation == null || presentation.id == _presented || !mounted) return;
    _presented = presentation.id;
    openChatArea(context, booru: _booru, opening: presentation.threadID);
  }

  @override
  void initState() {
    super.initState();
    ChatPetSession.shared.defaults = services.preferences.defaults;
    // The fixture's character plays from launch, so her store is made here instead of when the chatbots open.
    if (ChatFixture.petStage != null) ChatStore.shared;
    if (ChatFixture.petStage case 'open' || 'replies') ChatPetSession.shared.open = true;
    ChatStore.live.addListener(_chatAppeared);
    _chatAppeared();
    // Every library's site menu ends with Connect a Website, which opens the one shared sheet.
    WebsiteConnect.open = (context) => showWebsiteConnectionEditor(context, content: services.content, state: state, booru: services.booru);
    GridColumnsButton.openSettings = (context, mode) => showAppSheet<void>(
      context,
      builder: (context, controller) => mode == AppMode.manga
          ? SettingsView(dependencies: _settings, category: SettingsCategory.appearance, sheet: true, scrollController: controller)
          : BooruMoreView(
              dependencies: _booruPages.settings,
              category: SettingsCategory.appearance,
              // Marks the page as video mode's, which has its own grid keys.
              video: mode == AppMode.video ? (_) => const [] : null,
              sheet: true,
              scrollController: controller,
            ),
    );
    // Safe Mode keeps Saved and Explore to Safebooru; images saved from other servers stay hidden.
    services.booru.safeMode = () => _booru.safeMode;
    services.booru.applySafeMode();
    // The reader adds to Recently Opened Works from the first work it opens.
    services.recentWorks;
    services.recentImages;
    // Finished weeks and months become reports and recaps, as the native app does on launch.
    if (!services.isTesting) services.taste.prepareCompletedReports();
    services.coverQueue.askBeforeBulkFill = (pending, sites) {
      if (!mounted) {
        services.coverQueue.asksBeforeBulkFill = false;
        return;
      }
      showCoverFillSiteWarning(
        context,
        queue: services.coverQueue,
        pending: pending,
        sites: sites,
        addWebsite: () => showWebsiteConnectionEditor(context, content: services.content, state: state),
      );
    };
    // Filling in covers is the library's work: it waits until the library has been on screen.
    if (!services.isTesting) _stage.libraryOpened ? services.coverQueue.start() : services.coverQueue.setActive(false);
    _watchFirstRun();
    // Sync and the cover queue run only while the app is in front, as on iOS.
    _lifecycle = AppLifecycleListener(
      onStateChange: (value) {
        final active = value == AppLifecycleState.resumed;
        services.sync.setActive(active);
        services.downloads.setBackground(!active);
        if (!services.isTesting) services.coverQueue.setActive(active && _stage.libraryOpened);
        // Website favorites reach the network only for someone on the way to the library.
        if (!services.isTesting) unawaited(services.favorites.setActive(active && _stage.libraryWarm));
        if (!services.isTesting) unawaited(services.booruAccounts.setActive(active && _stage.libraryWarm));
        // The automatic backup every few days, also when the app comes back after days in the background.
        if (!services.isTesting && active) unawaited(services.backups.backUpIfDue());
        // A synced or restored start date may be earlier than this device's.
        if (!services.isTesting && active) unawaited(MemberBadge.shared.refresh(backups: services.backups.items.map((item) => item.createdAt)));
        // Days of use, for when a rating may be asked for (`StoreReview`).
        if (!services.isTesting && active) StoreReview.shared.opened();
        // The Usage page's time, while the app is in front.
        if (!services.isTesting) UsageRecorder.shared.setForeground(active);
        if (!services.isTesting && active) unawaited(_openFromSheetAlert());
      },
    );
    if (!services.isTesting) unawaited(_startSheetAlerts());
    _libraryWarm = _stage.libraryWarm;
    _libraryOpened = _stage.libraryOpened;
    _stage.addListener(_stageChanged);
    if (!services.isTesting) {
      _stage.addListener(_usageAreaChanged);
      StudyMode.shared.addListener(_usageAreaChanged);
      state.addListener(_usageAreaChanged);
      _usageAreaChanged();
      UsageRecorder.shared.setForeground(WidgetsBinding.instance.lifecycleState != AppLifecycleState.paused);
    }
    if (!services.isTesting && _libraryWarm) unawaited(services.favorites.setActive(true));
    if (!services.isTesting && _libraryWarm) unawaited(services.booruAccounts.setActive(true));
    if (!services.isTesting) services.sync.restore().then((_) => services.sync.setActive(true));
    // Packs the backup the launch step staged and copies it to Drive, once the app is up.
    if (!services.isTesting) unawaited(Future<void>.delayed(const Duration(seconds: 5), services.backups.afterLaunch));
    // Since when this person has used TEGNAL (the member badge), and the launcher icon chosen in the shop.
    if (!services.isTesting) {
      unawaited(AppIcons.shared.load());
      unawaited(
        Future<void>.delayed(const Duration(seconds: 6), () => MemberBadge.shared.refresh(backups: services.backups.items.map((item) => item.createdAt))),
      );
    }
  }

  late final AppLifecycleListener _lifecycle;
  HomeStage get _stage => HomeStage.shared;

  /// The part of the app on screen, for the Usage page's time: the home scene counts toward the app's
  /// time only; learning mode covers the library while it is shown.
  void _usageAreaChanged() {
    UsageRecorder.shared.setArea(
      _stage.atHome
          ? null
          : StudyMode.shared.active
          ? UsageArea.learning
          : switch (state.mode) {
              AppMode.manga => UsageArea.comics,
              AppMode.booru => UsageArea.image,
              AppMode.video => UsageArea.video,
            },
    );
  }

  bool _libraryWarm = false;
  bool _libraryOpened = false;

  /// Starts the library's background work as the home scene allows it.
  void _stageChanged() {
    if (services.isTesting) return;
    final resumed = WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (_stage.libraryWarm && !_libraryWarm) {
      _libraryWarm = true;
      unawaited(services.favorites.setActive(resumed));
      unawaited(services.booruAccounts.setActive(resumed));
    }
    if (_stage.libraryOpened && !_libraryOpened) {
      _libraryOpened = true;
      services.coverQueue.setActive(resumed);
      services.coverQueue.start();
    }
  }

  /// Whether the first-run website page is what the app shows: no comics website and no image server yet.
  bool get _isFirstRun => !services.content.isSiteVerified && services.booru.servers.isEmpty;

  /// With cheat-sheet alerts on, the job is handed this launch's words (the language may have changed).
  Future<void> _startSheetAlerts() async {
    if (await LabSheetAlerts.isOn()) await LabSheetAlerts.configure();
    await _openFromSheetAlert();
  }

  /// A tapped cheat-sheet alert opens the lab on the sheet.
  Future<void> _openFromSheetAlert() async {
    if (await LabSheetAlerts.takeOpen() && mounted) StudyMode.shared.enterLab(LabTab.sheet);
  }

  /// Shows viewing mode's onboarding once, on a new user's first arrival in viewing mode, as on iOS: not over the
  /// home scene, and not in learning mode, whose courses have onboardings of their own.
  /// Someone who already has a website or an image server (an update from a version without onboarding)
  /// is counted as done. Fixture runs show it only when `onboarding` names it.
  void _watchFirstRun() {
    final content = services.content;
    if (services.isTesting) {
      if (services.showsOnboarding) WidgetsBinding.instance.addPostFrameCallback((_) => _showOnboarding());
      return;
    }
    if (content.isOnboardingCompleted) return;
    if (!_isFirstRun) {
      content.isOnboardingCompleted = true;
      return;
    }
    if (_stage.libraryOnScreen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showOnboarding());
      return;
    }
    void arrived() {
      if (!_stage.libraryOnScreen) return;
      _stage.removeListener(arrived);
      _showOnboarding();
    }

    _stage.addListener(arrived);
  }

  void _showOnboarding() {
    if (!mounted || (!services.isTesting && services.content.isOnboardingCompleted)) return;
    OnboardingView.show(context, content: services.content, imports: _imports, state: state, drive: AppPlatform.hasDriveSync ? services.sync : null);
  }

  /// "Replay Onboarding" in either mode's Settings.
  void _replayOnboarding(BuildContext context) =>
      OnboardingView.show(context, content: services.content, imports: _imports, state: state, drive: AppPlatform.hasDriveSync ? services.sync : null);

  @override
  void dispose() {
    ChatStore.live.removeListener(_chatAppeared);
    _chat?.removeListener(_chatChanged);
    _stage.removeListener(_stageChanged);
    if (!services.isTesting) {
      _stage.removeListener(_usageAreaChanged);
      StudyMode.shared.removeListener(_usageAreaChanged);
      state.removeListener(_usageAreaChanged);
    }
    _lifecycle.dispose();
    _booruPages.dispose();
    _videoPages.dispose();
    super.dispose();
  }

  late final _booru = BooruContext(
    state: state,
    store: services.booru,
    source: services.booruSource,
    thumbnails: services.booruThumbnails,
    viewerImages: services.booruViewerImages,
    database: services.database,
    preferences: services.preferences.defaults,
    booruDefaults: services.preferences.booruDefaults,
    downloads: _downloads,
    fixture: services.isTesting,
    refreshSaved: services.isTesting
        ? null
        : () async {
            await Future.wait([services.booruAccounts.refresh(), if (AppPlatform.hasDriveSync) services.sync.synchronize()]);
          },
  );

  late final _imports = ImportContext(
    booru: _booru,
    database: services.database,
    startCoverQueue: services.coverQueue.start,
    libraryChanged: _library.notifyChanged,
    content: services.content,
  );

  late final _taste = TasteContext(
    controller: services.taste,
    booru: _booru,
    comics: _contentRoutes,
    images: services.images,
    explore: () => state.tab = AppTab.works,
  );

  void _openTasteSettings(BuildContext context, TasteMode mode) => Navigator.of(context).push(
    CupertinoPageRoute<void>(
      builder: (_) => TasteSettingsView(taste: _taste, mode: mode),
    ),
  );

  void _openUsage(BuildContext context) =>
      Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => UsageDashboard(sources: UsageSources.of(_taste))));

  late final _booruPages = BooruRootPages(
    booru: _booru,
    content: services.content,
    library: _library,
    importLinks: () => WebsiteImportLinks(imports: _imports),
    settings: BooruSettingsDependencies(
      booru: _booru,
      content: services.content,
      version: services.version,
      openOnboarding: _replayOnboarding,
      openImportData: (context) => showImportData(context, _imports),
      openUsage: _openUsage,
      openTasteSettings: (context) => _openTasteSettings(context, TasteMode.booru),
      openLibraryManagement: (context) =>
          Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => LibraryManagementView(library: _management, booru: true))),
      maintenanceLinks: (context) => LibraryMaintenanceLinks(library: _management, booru: true),
      resetSettings: () {
        final wasSafe = _booru.safeMode;
        ModeSettingsReset.reset(booru: true, content: services.content, preferences: services.preferences);
        if (wasSafe) services.booru.leaveSafeMode();
        services.booru.safeModeChanged();
        state.appearanceChanged();
      },
      sync: AppPlatform.hasDriveSync ? (context) => DriveSyncSection(sync: services.sync) : null,
      invitation: (context) => DiscordInvitationBanner(invitation: services.invitation),
    ),
  );

  /// Video mode: image mode's Settings pages with its own Video Playback page; hidden in Safe Mode.
  late final _videoPages = VideoRootPages(
    state: state,
    settings: _booruPages.settings,
    safeMode: () => _booru.adultModesClosed,
    content: services.content,
    booru: services.booru,
    importLinks: () => WebsiteImportLinks(imports: _imports),
    taste: _taste,
    syncLibrary: AppPlatform.hasDriveSync ? services.sync.synchronize : null,
  );

  late final _downloads = DownloadsContext(
    store: services.downloads,
    content: services.content,
    database: services.database,
    preferences: services.preferences.defaults,
  );

  late final _management = LibraryManagementContext(
    database: services.database,
    images: services.booru,
    content: services.content,
    coverQueue: services.coverQueue,
    backups: services.backups,
    restored: () {
      services.coverQueue.start();
      services.sync.libraryRestored();
      services.sync.synchronize();
    },
    sync: AppPlatform.hasDriveSync ? services.sync : null,
  );

  SettingsDependencies get _settings => SettingsDependencies(
    state: state,
    content: services.content,
    database: services.database,
    preferences: services.preferences.defaults,
    library: _library,
    version: services.version,
    openDownloads: (context) => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => DownloadsView(downloads: _downloads))),
    openOnboarding: _replayOnboarding,
    openImportData: (context) => showImportData(context, _imports),
    openUsage: _openUsage,
    openLibraryManagement: (context) => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => LibraryManagementView(library: _management))),
    maintenanceLinks: (context) => LibraryMaintenanceLinks(library: _management),
    openTasteSettings: (context) => _openTasteSettings(context, TasteMode.comics),
    safeMode: (context) => SafeModeSection(booru: _booru),
    openAddons: (context) => Navigator.of(context).push(
      CupertinoPageRoute<void>(
        builder: (_) => AddonsView(booru: services.booru, mode: AddonMode.comics),
      ),
    ),
    recentWorks: services.recentWorks,
    booru: _booru,
    openWork: (context, id) => _contentRoutes.openThumbnail(context, id),
    resetSettings: () => ModeSettingsReset.reset(booru: false, content: services.content, preferences: services.preferences),
    siteAccount: AppPlatform.hasWebView
        ? (context, site) => SiteAccountSection(site: site, content: services.content, database: services.database, startCoverQueue: services.coverQueue.start)
        : null,
    sync: AppPlatform.hasDriveSync ? (context) => DriveSyncSection(sync: services.sync) : null,
    invitation: (context) => DiscordInvitationBanner(invitation: services.invitation),
  );

  @override
  Widget build(BuildContext context) {
    // The home scene lies over the library and learning mode until one of them is chosen.
    return DriveSuggestionGate(
      sync: AppPlatform.hasDriveSync ? services.sync : null,
      content: services.content,
      footprint: () => DriveFootprint.of(database: services.database, images: services.booru),
      isTesting: services.isTesting,
      child: BackupReminderGate(
        database: services.database,
        images: services.booru,
        sync: AppPlatform.hasDriveSync ? services.sync : null,
        footprint: () => DriveFootprint.of(database: services.database, images: services.booru),
        isTesting: services.isTesting,
        child: SiteFavoritesSetupGate(
          sync: services.favorites,
          images: services.booruAccounts,
          onboarded: () => services.content.isOnboardingCompleted,
          child: BooruFolderStyleGate(
            store: services.booru,
            state: state,
            // A large removal from another device, or of this device's own library, waits for the person.
            child: LibrarySyncHoldGate(
              sync: AppPlatform.hasDriveSync && !services.isTesting ? services.sync : null,
              content: services.content,
              backUp: services.backups.backUpNow,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: HomeRoot(stage: _stage, freeze: widget.homeFreeze, library: _libraryPlace, study: (context) => _studyPlace()),
                  ),
                  // A character whose task plays in Image Mode sits over the app until she is put away.
                  const Positioned.fill(child: ChatPet(place: ChatPetPlace.library)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Learning mode as a place of its own: it takes the whole screen, its own dock included. It shows the course on screen
  /// on its engine: the 2D AI course's own screens, or the deck that the AI lab and every imported course play on.
  /// It opens on the AI lab.
  Widget _studyPlace() => ListenableBuilder(
    listenable: StudyMode.shared,
    builder: (context, _) {
      final tags = StudyMode.shared.engine == LearningEngine.tags;
      return AnimatedSwitcher(
        duration: const Duration(milliseconds: 350),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          final course = child.key == const ValueKey('tags');
          return SlideTransition(
            position: Tween(begin: Offset(course ? 1 : -1, 0), end: Offset.zero).animate(animation),
            child: child,
          );
        },
        child: tags
            ? KeyedSubtree(
                key: const ValueKey('tags'),
                // Each course on this engine gets its own screens, built for its own path.
                child: StudyModeRoot(key: ValueKey(StudyMode.shared.courseID), booru: _booru),
              )
            : KeyedSubtree(
                // Each deck course gets its own lab, so nothing of one course's screens is left in another's.
                key: ValueKey('deck:${StudyMode.shared.courseID}'),
                child: LabRoot(booru: services.booru),
              ),
      );
    },
  );

  Widget _libraryPlace(BuildContext context) {
    // `RetainedModeContainer`: both libraries stay alive while the other one shows.
    return CupertinoPageScaffold(
      resizeToAvoidBottomInset: false,
      child: ListenableBuilder(
        listenable: state,
        builder: (context, _) => ListenableBuilder(
          listenable: services.taste,
          builder: (context, _) => RootBanner(
            banner: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (state.mode != AppMode.video) ImportReminderBanner(imports: _imports),
                if (!_hidesComics && state.mode != AppMode.video) TasteRecapBanner(taste: _taste, mode: _taste.mode, open: () => _openRecap(_taste.mode)),
              ],
            ),
            height: state.mode == AppMode.video
                ? 0
                : (ImportReminderBanner.isVisible(_imports) ? ImportReminderBanner.height : 0) +
                      (_hidesComics || services.taste.pendingRecap(_taste.mode) == null ? 0 : _recapBannerHeight),
            child: IndexedStack(
              index: AppMode.values.indexOf(state.mode),
              children: [
                _mangaTabs(),
                RootTabView(
                  state: state,
                  showsSiteCooldown: true,
                  pages: {
                    ..._booruPages.pages(),
                    AppTab.insights: TabNavigator(
                      active: state.mode == AppMode.booru && state.tab == AppTab.insights,
                      builder: (context) => TasteDashboard(taste: _taste, mode: TasteMode.booru, isRoot: true),
                    ),
                  },
                ),
                RootTabView(
                  key: ValueKey('video.${_booru.adultModesClosed}'),
                  state: state,
                  pages: _videoPages.pages(),
                  showsSiteCooldown: true,
                  pageInset: _videoPages.pageInset,
                  listenable: _videoPages.listenable,
                  accessory: _videoPages.accessory,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The arrival banner's height: 44 pt row, its padding and margins.
  static const double _recapBannerHeight = 6 + 12 + 44 + 12 + 6;

  /// Opens the new issue from the arrival banner, over the current tab.
  void _openRecap(TasteMode mode) {
    final date = services.taste.pendingRecap(mode);
    Navigator.of(context)
        .push(
          CupertinoPageRoute<void>(
            builder: (context) => RecapHomeView(taste: _taste, mode: mode, opening: date, onBack: () => Navigator.of(context).pop()),
          ),
        )
        .then((_) => services.taste.dismissRecap(mode));
  }

  /// Opens a waiting work, whose number names the same work on every connected site; the reader
  /// pages on through the list.
  void _readQueued(BuildContext context, int id) {
    _contentRoutes.read(context, id, page: 1, queue: true);
  }

  void _showQueue(BuildContext context) => showAppSheet<void>(
    context,
    grabber: true,
    builder: (sheetContext, controller) => ReadingQueueView(
      queue: services.readingQueue,
      scrollController: controller,
      isSaved: (id) => _contentRoutes.database.getWork(id) != null,
      save: (rowContext, item) => _contentRoutes.toggleBookmark(rowContext, item.id, null, site: item.site, known: item),
      read: (id) {
        Navigator.of(sheetContext).pop();
        _readQueued(context, id);
      },
    ),
  );

  /// Safe Mode keeps Comics Mode to Safebooru's pools, so what comes from comics websites stays out of sight.
  bool get _hidesComics => state.mode == AppMode.manga && _booru.adultModesClosed;

  Widget _mangaTabs() {
    final safe = _booru.adultModesClosed;
    // Each tab's navigator starts afresh when Safe Mode swaps its root screen.
    Key key(AppTab tab) => ValueKey('manga.${tab.name}.$safe');
    return RootTabView(
      state: state,
      queue: safe ? null : services.readingQueue,
      readQueued: _readQueued,
      showQueue: _showQueue,
      pages: {
        AppTab.folders: TabNavigator(
          key: key(AppTab.folders),
          active: state.mode == AppMode.manga && state.tab == AppTab.folders,
          builder: (context) => safe ? SafeModeComicsPlaceholder(state: state, title: 'Saved') : FoldersView(state: state, routes: _library),
        ),
        AppTab.works: TabNavigator(
          key: key(AppTab.works),
          active: state.mode == AppMode.manga && state.tab == AppTab.works,
          builder: (context) {
            // Safe Mode browses Safebooru's pools, as before a comics website is connected.
            final server = _booru.store.selectedServers.firstOrNull;
            if (safe && server != null) return BooruPoolsView(booru: _booru, server: server, root: state);
            return _ExploreRoot(
              state: state,
              services: services,
              importLinks: WebsiteImportLinks(imports: _imports),
            );
          },
        ),
        AppTab.artists: TabNavigator(
          key: key(AppTab.artists),
          active: state.mode == AppMode.manga && state.tab == AppTab.artists,
          builder: (context) => safe
              ? SafeModeComicsPlaceholder(state: state, title: 'Tags')
              : CollectionsView(
                  state: state,
                  routes: _library,
                  preferences: services.preferences.defaults,
                  headerActions: [ComicSiteMenu(content: services.content, grouped: true)],
                ),
        ),
        AppTab.settings: SettingsSplitHost(
          state: state,
          active: state.mode == AppMode.manga && state.tab == AppTab.settings,
          builder: (context) => SettingsView(dependencies: _settings),
        ),
        AppTab.insights: TabNavigator(
          key: key(AppTab.insights),
          active: state.mode == AppMode.manga && state.tab == AppTab.insights,
          builder: (context) =>
              safe ? SafeModeComicsPlaceholder(state: state, title: 'Smart') : TasteDashboard(taste: _taste, mode: TasteMode.comics, isRoot: true),
        ),
      },
    );
  }
}

/// Explore, or the website setup until a comics website is connected.
class _ExploreRoot extends StatelessWidget {
  const _ExploreRoot({required this.state, required this.services, this.importLinks});
  final AppState state;
  final AppServices services;
  final Widget? importLinks;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: services.content,
    builder: (context, _) {
      final content = services.content;
      final routes = ContentRoutes(
        state: state,
        content: content,
        database: services.database,
        images: services.images,
        preferences: services.preferences.defaults,
        bookmarks: services.bookmarks,
        downloads: DownloadsContext(store: services.downloads, content: content, database: services.database, preferences: services.preferences.defaults),
      );
      if (!content.isSiteVerified) {
        final top = rootContentTop(context);
        return Stack(
          children: [
            Positioned.fill(
              child: WebsiteSetupView(
                content: content,
                state: state,
                importLinks: importLinks,
                topInset: top,
                bottomInset: tabBarClearance(context),
                folderKind: LocalFolderKind.comics,
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: RootHeader(title: L10n.text('Explore'), state: state),
            ),
          ],
        );
      }
      // `ContentEntryView(embedded: true)`: the website itself when the embedded browser is on.
      if (content.useEmbeddedBrowser && !LocalFolders.isSite(content.mangaSiteAddress)) {
        return InAppMangaBrowserView(key: ValueKey('browser:${content.mangaSiteAddress}'), embedded: true, state: state);
      }
      return ExploreView(
        // A combined list stays when opening a work checks another website.
        key: ValueKey(content.listsSeveralComicSites ? '*' : content.mangaSiteAddress),
        state: state,
        source: content.source,
        images: services.images,
        database: services.database,
        content: content,
        isActive: state.tab == AppTab.works && state.mode == AppMode.manga,
        search: (text) => routes.search(context, text),
        openGallery: (id) => routes.openThumbnail(context, id),
        details: (id) => routes.openGallery(context, id),
        bookmark: (id, gallery, {site, images}) => routes.toggleBookmark(context, id, gallery, aboveTabBar: true, site: site, images: images),
      );
    },
  );
}
