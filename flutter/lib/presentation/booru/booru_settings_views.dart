import 'censor_settings_view.dart';

import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../works/comics_tag_row.dart' show GridColumnsButton;
import '../../app/localization.dart';
import '../../core/local_folders/local_folder_images.dart';
import '../../core/local_folders/local_folders.dart';
import '../local_folders/local_folder_views.dart';
import '../../core/booru/booru_account.dart';
import '../../core/content/manga_urls.dart' show ContentPreferences;
import '../../core/video/video_playback.dart' show VideoPlayback, VideoPreferences;
import '../video/video_library_view.dart' show VideoSettingsView;
import '../../core/booru/booru_browser.dart';
import '../../core/booru/booru_models.dart';
import '../../core/content/content_environment.dart';
import '../../core/content/content_errors.dart';
import '../../core/support/l10n.dart';
import '../../core/support/network_bypass.dart' show BypassMode, NetworkBypass;
import '../content/explore_view.dart' show ContentUnavailable;
import '../content/gallery_detail_view.dart' show GlassIconButton;
import '../content/reader_view.dart';
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../../core/storage/folder_rules.dart';
import '../library/folder_rule_editor.dart';
import '../navigation/app_header.dart';
import '../navigation/app_state.dart';
import '../navigation/root_tab_view.dart';
import '../../core/addons/addon_models.dart';
import '../../core/addons/addon_store.dart';
import '../settings/addons_view.dart';
import '../settings/downloads_view.dart';
import '../settings/settings_home.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';
import '../settings/settings_view.dart' show DeveloperSection, GlassIconToolbarButton, LicensesPage, PrivacyPolicyPage, ThumbnailGestureSettings;
import '../settings/site_account_section.dart' show WebCookies;
import '../settings/website_setup.dart';
import 'booru_account_views.dart';
import 'booru_common.dart';
import '../challenge/challenge_library_view.dart';
import '../chat/chat_area_views.dart';
import '../chat/chat_views.dart';
import 'booru_feed_view.dart';
import '../design/alert_dialog.dart';
import '../../core/support/mode_settings.dart' show AppTheme, ModeSettingsReset;
import '../content/feed_title_translation.dart';
import '../content/image_translation.dart';
import '../../core/content/recent_works.dart';
import '../settings/recent_works_page.dart';
import '../../core/support/app_platform.dart';
import '../settings/privacy_security_view.dart';
import '../lab/member_badge_view.dart' show MemberBadgeSection;
import '../study/study_home_view.dart';
import '../home/home_settings.dart';
import '../design/ios_controls.dart';
import '../settings/settings_split.dart';

/// What the More tab shares with comics Settings.
class BooruSettingsDependencies {
  const BooruSettingsDependencies({
    required this.booru,
    required this.content,
    required this.version,
    this.openLibraryManagement,
    this.maintenanceLinks,
    this.openOnboarding,
    this.resetSettings,
    this.sync,
    this.invitation,
    this.openTasteSettings,
    this.openImportData,
    this.openUsage,
  });

  final BooruContext booru;

  /// Opens Taste Analysis, a page of Settings' top level.
  final void Function(BuildContext context)? openTasteSettings;

  /// Opens the Import Data screen onboarding shows: a page of Settings' top level.
  final void Function(BuildContext context)? openImportData;

  /// Opens Usage, the record of using TEGNAL: a page of Settings' top level.
  final void Function(BuildContext context)? openUsage;
  final ContentEnvironment content;
  final String version;
  final void Function(BuildContext context)? openLibraryManagement;

  /// `LibraryMaintenanceLinks(booru: true)`: Organize Saved Works on the Library & Storage page.
  final Widget Function(BuildContext context)? maintenanceLinks;

  /// "Replay Onboarding" under Help & Privacy.
  final void Function(BuildContext context)? openOnboarding;
  final VoidCallback? resetSettings;
  final Widget Function(BuildContext context)? sync;
  final Widget Function(BuildContext context)? invitation;
}

/// `BooruMoreView`: image mode's settings, with each selected server's filters and connection.
class BooruMoreView extends StatefulWidget {
  const BooruMoreView({super.key, required this.dependencies, this.category, this.video, this.sheet = false, this.scrollController});

  /// A page opened on its own in a sheet, closed with Done.
  final bool sheet;
  final ScrollController? scrollController;
  final BooruSettingsDependencies dependencies;

  /// Video mode's Settings: its own rows on top, its own pages, search list, appearance, translation
  /// language and reset. None of image mode's pages are there, and nothing there changes image mode.
  final List<Widget> Function(BuildContext context)? video;

  /// A page of Settings; null for its top level.
  final SettingsCategory? category;

  @override
  State<BooruMoreView> createState() => _BooruMoreViewState();
}

class _BooruMoreViewState extends State<BooruMoreView> {
  bool _cacheCleared = false;

  BooruSettingsDependencies get _deps => widget.dependencies;
  BooruContext get _booru => _deps.booru;
  bool get _video => widget.video != null;

  @override
  void initState() {
    super.initState();
    _booru.store.addListener(_changed);
    GridColumnsButton.changes.addListener(_changed);
  }

  @override
  void dispose() {
    GridColumnsButton.changes.removeListener(_changed);
    _booru.store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _setBrowser(String key, Object? value) {
    setState(() => _booru.preferences.set(key, value));
    // Open lists take the new grid at once.
    GridColumnsButton.changes.value++;
  }

  void _setViewer(String key, Object? value) => setState(() => _booru.booruDefaults.set(key, value));

  /// What the Settings Assistant changes: these screens' stores, restyling and reloading strings as they do.
  late final _assistant = SettingsEnvironment(
    content: _deps.content,
    booru: _booru,
    appearanceChanged: _booru.state.appearanceChanged,
    languageChanged: () async {
      await loadLocalization(_booru.preferences);
      _booru.state.appearanceChanged();
      if (mounted) setState(() {});
    },
  );

  void _push(Widget Function(BuildContext context) builder) => Navigator.of(context).push(CupertinoPageRoute<void>(builder: builder));

  Future<void> _setLanguage(String value) async {
    _booru.preferences.set('app.language', value);
    await loadLocalization(_booru.preferences);
    _booru.state.appearanceChanged();
    if (mounted) setState(() {});
  }

  Future<void> _clearCache() async {
    final clear = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Clear Image Cache?')),
        content: Text(L10n.text('Saved favorites are kept. Images will be downloaded again when needed.')),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Clear Image Cache'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    if (clear != true) return;
    await _booru.thumbnails.clear();
    await _booru.viewerImages.clear();
    if (mounted) setState(() => _cacheCleared = true);
  }

  Future<void> _confirmReset() async {
    final reset = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Reset Settings to Defaults?')),
        message: Text(
          L10n.text(
            'Resets this mode’s appearance, browsing and viewer options. Libraries, website connections, sign-in details and iCloud settings are kept.',
          ),
        ),
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Reset')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (reset != true) return;
    if (_video) {
      ModeSettingsReset.resetVideo(browser: _booru.preferences, video: ContentPreferences.defaults);
      VideoPlayback.shared.isMuted = VideoPreferences.muted;
      GridColumnsButton.changes.value++;
      FeedTitleTranslation.changed();
    } else {
      _deps.resetSettings?.call();
    }
    _booru.state.appearanceChanged();
    if (mounted) setState(() {});
  }

  /// Opens a page of Settings; Taste Analysis, Add-ons and Privacy & Security are screens of their own.
  void _open(SettingsCategory category) {
    // Video mode opens only its own pages.
    if (!SettingsCategory.shown(video: _video).contains(category)) return;
    switch (category) {
      case SettingsCategory.playback:
        _push((_) => const VideoSettingsView());
      case SettingsCategory.taste:
        _deps.openTasteSettings?.call(context);
      case SettingsCategory.importData:
        _deps.openImportData?.call(context);
      case SettingsCategory.usage:
        _deps.openUsage?.call(context);
      case SettingsCategory.addons:
        _push((_) => AddonsView(booru: _booru.store, mode: AddonMode.images));
      case SettingsCategory.privacy:
        _push((_) => const PrivacySecurityView());
      case SettingsCategory.network:
        _push((_) => const NetworkSettingsView());
      default:
        _push((_) => BooruMoreView(dependencies: _deps, category: category, video: widget.video));
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = (widget.sheet ? FormColors.row : FormColors.listRow).resolveFrom(context);
    final preferences = _booru.preferences;
    final viewer = _booru.booruDefaults;
    final store = _booru.store;
    Widget section({String? header, String? footer, required List<Widget> children}) => FormSection(
      prominentHeader: true,
      rowColor: row,
      header: header == null ? null : Text(header),
      footer: footer == null ? null : Text(footer),
      children: children,
    );
    final category = widget.category;
    if (category == null) {
      final top = rootContentTop(context);
      return ColoredBox(
        color: FormColors.listBackground.resolveFrom(context),
        child: Stack(
          children: [
            Positioned.fill(
              child: ListView(
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                padding: EdgeInsets.only(top: top + 20, bottom: tabBarClearance(context)),
                children: [
                  ListenableBuilder(
                    listenable: AddonRuntime.shared,
                    builder: (context, _) => SettingsHome(
                      booru: true,
                      video: _video,
                      open: _open,
                      assistant: _assistant,
                      addonsCount: _video ? null : AddonRuntime.shared.effects.enabledCount(AddonMode.images),
                      leading: [if (_deps.invitation != null) _deps.invitation!(context)],
                      bottom: const [MemberBadgeSection(), DeveloperSection()],
                      // The servers and the places they lead come first, as an account does in the system Settings app.
                      top: widget.video != null
                          ? widget.video!(context)
                          : [
                              SettingsLinkRow(
                                title: L10n.text('Servers'),
                                symbol: (color) => ServerRackSymbol(color: color),
                                tile: SystemColors.blue,
                                onTap: () => _push((context) => BooruServersView(booru: _booru, content: _deps.content)),
                              ),
                              SettingsLinkRow(
                                title: L10n.text('Challenge Roulette'),
                                symbol: (color) => DiceSymbol(color: color),
                                tile: SystemColors.purple,
                                onTap: () => _push((context) => ChallengeLibraryView(booru: _booru)),
                              ),
                              // The chatbots open as their own space over everything, with their own dock (§8.1).
                              ChatSettingsRow(onTap: () => openChatArea(context, booru: _booru)),
                              if (store.servers.isNotEmpty)
                                SettingsLinkRow(
                                  title: L10n.text('Pools'),
                                  icon: CupertinoIcons.rectangle_stack_fill,
                                  tile: SystemColors.brown,
                                  onTap: () => _push(
                                    (context) => store.selectedServers.length == 1
                                        ? BooruPoolsView(booru: _booru, server: store.selectedServers.first)
                                        : BooruPoolServersView(booru: _booru),
                                  ),
                                ),
                            ],
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              // In a split Settings the window draws the mode switch, centred over both columns.
              child: RootHeader(title: L10n.text('Settings'), state: _booru.state, showsModeSwitch: SettingsSplit.showsModeSwitch(context)),
            ),
          ],
        ),
      );
    }
    // Video mode keeps its own density: its cards are wide, where the others' are tall.
    final grid = _video ? 'video.' : 'booru.';
    if (category == SettingsCategory.viewer) return ReaderSettingsView(preferences: viewer, booru: true, page: true);
    const automatic = 0;
    final columnOptions = [(automatic, L10n.text('Automatic')), for (var count = 1; count <= 5; count++) (count, '$count')];
    const columnHelp =
        'Automatic fits the columns to the screen, and cards grow a little on larger screens such as tablets. A number sets the columns on a phone; larger screens add columns in proportion.';
    final remember = viewer.boolean('booru.rememberHistory') ?? true;
    final List<Widget> children = switch (category) {
      SettingsCategory.browsing => [
        section(
          header: L10n.text('Browsing'),
          children: [
            SettingsLinkRow(
              title: L10n.text('Thumbnail Gestures'),
              symbol: (color) => HandTapSymbol(size: 22, color: color),
              onTap: () => _push((context) => const ThumbnailGestureSettings(booru: true)),
            ),
            if (AppPlatform.hasWebView)
              SettingsToggleRow(
                title: L10n.text('Use Embedded Browser'),
                help: L10n.text('Opens the website instead of the app’s native screens. Try this if a website does not load correctly.'),
                icon: CupertinoIcons.compass,
                value: _booru.useEmbeddedBrowser,
                onChanged: (value) => setState(() => _booru.useEmbeddedBrowser = value),
              ),
            SettingsToggleRow(
              title: L10n.text('Group Works by Artist'),
              help: L10n.text('When one artist posts several works close together, Explore shows them as one row you swipe through. When off, every work has its own card.'),
              icon: CupertinoIcons.rectangle_stack_person_crop,
              value: _booru.groupsArtists,
              onChanged: (value) => setState(() => _booru.groupsArtists = value),
            ),
            SettingsToggleRow(
              title: L10n.text('Group Unknown Artists Together'),
              help: L10n.text('Works that name no artist are shown together as one row too. Their artists often differ, so this is off unless you turn it on.'),
              icon: CupertinoIcons.question_square,
              value: _booru.groupsUnknownArtists,
              onChanged: _booru.groupsArtists ? (value) => setState(() => _booru.groupsUnknownArtists = value) : null,
            ),
          ],
        ),
        settingsSectionGap,
        section(
          header: L10n.text('Explore & Search Filters'),
          footer: L10n.text('Each server keeps its own tag blacklist, which hides images in Explore and in searches.'),
          children: [
            SettingsLinkRow(
              title: L10n.text('Tag Blacklist'),
              icon: CupertinoIcons.eye_slash,
              onTap: () => _push(
                (context) => store.servers.length == 1
                    ? BooruBlacklistView(booru: _booru, server: store.servers.first)
                    : BooruServersView(booru: _booru, content: _deps.content),
              ),
            ),
          ],
        ),
        settingsSectionGap,
        section(
          header: L10n.text('Search History'),
          children: [
            SettingsToggleRow(title: L10n.text('Remember Search History'), value: remember, onChanged: (value) => _setViewer('booru.rememberHistory', value)),
            SettingsPickerRow<int>(
              title: L10n.text('Keep History'),
              enabled: remember,
              options: [(3, L10n.text('3 Days')), (7, L10n.text('7 Days')), (30, L10n.text('30 Days')), (0, L10n.text('Always'))],
              selected: viewer.integerOrNull('search.retentionDays') ?? 0,
              onSelected: (value) => _setViewer('search.retentionDays', value),
            ),
            if (RecentImages.shared case final recents?) ...RecentWorksSettingsRows.images(context, recents: recents, booru: _booru),
          ],
        ),
      ],
      SettingsCategory.appearance => [
        section(
          header: L10n.text('Appearance'),
          children: [
            SettingsSegmentedRow<String>(
              options: [('dark', L10n.text('Dark Mode')), ('light', L10n.text('Light Mode')), ('system', L10n.text('System Default'))],
              selected: _video ? AppTheme.storedVideoValue(preferences) : preferences.string('booru.app_theme') ?? 'dark',
              onSelected: (value) {
                _setBrowser(_video ? AppTheme.videoKey : 'booru.app_theme', value);
                _booru.state.appearanceChanged();
              },
            ),
            SettingsSegmentedRow<int>(
              title: L10n.text('Folder Columns'),
              help: L10n.text(columnHelp),
              options: columnOptions,
              selected: preferences.integer('${grid}folder_columns').clamp(0, 5),
              onSelected: (value) => _setBrowser('${grid}folder_columns', value),
            ),
            SettingsSegmentedRow<int>(
              title: L10n.text('Grid Columns'),
              help: L10n.text(columnHelp),
              options: columnOptions,
              selected: preferences.integer('${grid}grid_columns').clamp(0, 5),
              onSelected: (value) => _setBrowser('${grid}grid_columns', value),
            ),
            SettingsToggleRow(
              title: L10n.text('Show Without Spacing'),
              help: L10n.text('Removes the gaps and outer margins around artwork and folder thumbnails.'),
              value: preferences.boolean('${grid}grid.noPadding') ?? false,
              onChanged: (value) => _setBrowser('${grid}grid.noPadding', value),
            ),
            if (!_video)
              SettingsToggleRow(
                title: L10n.text('Fit Entire Thumbnails'),
                help: L10n.text('Shows the whole image inside each thumbnail. When off, thumbnails fill the card and may crop the edges.'),
                value: _booru.fitsThumbnails,
                onChanged: (value) => _setViewer('booru.fitThumbnails', value),
              ),
            if (!_video)
              SettingsPickerRow<BooruImageQuality>(
                key: const ValueKey('settings.thumbnailQuality'),
                title: L10n.text('Thumbnail Quality'),
                help: L10n.text('How large the pictures in grids load. Automatic uses the website’s thumbnails, in a sharper size where the website offers one. Low uses the smallest. High and Highest load larger pictures, which look sharper but use more data and take longer to load.'),
                options: [for (final level in BooruImageQuality.thumbnailLevels) (level, level.title)],
                selected: _booru.thumbnailQuality,
                onSelected: (value) => _setViewer(BooruImageQuality.thumbnailKey, value.rawValue),
              ),
          ],
        ),
      ],
      SettingsCategory.language => [
        section(
          header: L10n.text('Language'),
          children: [
            SettingsPickerRow<String>(
              title: L10n.text('App Language'),
              options: [('system', L10n.text('System Language')), ('en', 'English'), ('ko', '한국어'), ('ja', '日本語')],
              selected: preferences.string('app.language') ?? 'system',
              onSelected: _setLanguage,
            ),
            // Video mode translates only its list titles, so its translation language stays here; image mode's is in
            // the Translation section below.
            if (_video && AppPlatform.hasImageTranslation)
              SettingsLinkRow(
                title: L10n.text('Translation Language'),
                icon: CupertinoIcons.text_bubble,
                onTap: () => _push(
                  (_) => TranslationLanguagePage(preferences: FeedTitleTranslation.store(video: true), languageKey: FeedTitleTranslation.videoLanguageKey),
                ),
              ),
          ],
        ),
        if (!_video && AppPlatform.hasImageTranslation) ...[
          settingsSectionGap,
          CloudTranslationSwitchSection(booru: true, rowColor: row, onChanged: () => setState(() {})),
          settingsSectionGap,
          ReaderTranslationSettingsSection(preferences: viewer, booru: true, rowColor: row),
        ],
        // Video titles can show translated; image mode's posts have none.
        if (_video && AppPlatform.hasImageTranslation) ...[
          settingsSectionGap,
          section(
            footer: L10n.text('feed.titleTranslation.footer.video'),
            children: [
              SettingsToggleRow(
                title: L10n.text('Translate Titles in Lists'),
                icon: CupertinoIcons.text_bubble,
                value: FeedTitleTranslation.isOn(video: true),
                onChanged: (value) => setState(() => FeedTitleTranslation.setOn(value, video: true)),
              ),
            ],
          ),
        ],
      ],
      SettingsCategory.library => [
        section(
          children: [
            SettingsLinkRow(
              title: L10n.text('Downloads'),
              icon: CupertinoIcons.arrow_down_circle,
              onTap: () => _push((context) => DownloadsView(downloads: _booru.downloads, booru: true)),
            ),
            SettingsLinkRow(
              title: L10n.text('Smart Folders'),
              icon: CupertinoIcons.sparkles,
              onTap: () => _push((context) => BooruFolderRulesPage(booru: _booru)),
            ),
          ],
        ),
        if (_deps.maintenanceLinks != null) ...[settingsSectionGap, _deps.maintenanceLinks!(context)],
        if (_deps.sync != null) ...[settingsSectionGap, _deps.sync!(context)],
        settingsSectionGap,
        section(
          header: L10n.text('Data & Storage'),
          children: [
            SettingsLinkRow(
              title: L10n.text('Library Management'),
              symbol: (color) => ExternalDriveSymbol(color: color),
              onTap: _deps.openLibraryManagement == null ? null : () => _deps.openLibraryManagement!(context),
            ),
            SettingsLinkRow(
              title: L10n.text(_cacheCleared ? 'Image Cache Cleared' : 'Clear Image Cache'),
              help: L10n.text(
                'Deletes temporary thumbnails and viewer images from this device. Your saved works stay in the library; images download again when needed.',
              ),
              tinted: true,
              chevron: false,
              onTap: _clearCache,
            ),
          ],
        ),
      ],
      SettingsCategory.start => [
        SafeModeSection(booru: _booru, rowColor: row),
        settingsSectionGap,
        // Censor, under Safe Mode as on iOS.
        CensorSettingsLink(rowColor: row),
        settingsSectionGap,
        HomeStartSettings(rowColor: row),
      ],
      SettingsCategory.help => [
        section(
          header: L10n.text('Help & Privacy'),
          children: [
            if (_deps.openOnboarding case final open?)
              SettingsLinkRow(
                key: const Key('settings.onboarding'),
                title: L10n.text('Replay Onboarding'),
                icon: CupertinoIcons.sparkles,
                chevron: false,
                onTap: () => open(context),
              ),
            SettingsLinkRow(title: L10n.text('Privacy Policy'), icon: CupertinoIcons.hand_raised, onTap: () => _push((_) => const PrivacyPolicyPage())),
            SettingsLinkRow(title: L10n.text('Open Source Licenses'), icon: CupertinoIcons.doc_text, onTap: () => _push((_) => const LicensesPage())),
            SettingsValueRow(title: L10n.text('Version'), value: _deps.version),
            SettingsLinkRow(
              title: L10n.text('Reset Settings to Defaults'),
              destructive: true,
              chevron: false,
              onTap: _deps.resetSettings == null ? null : _confirmReset,
            ),
          ],
        ),
      ],
      SettingsCategory.viewer ||
      SettingsCategory.taste ||
      SettingsCategory.addons ||
      SettingsCategory.privacy ||
      SettingsCategory.network ||
      SettingsCategory.importData ||
      SettingsCategory.playback ||
      SettingsCategory.usage => const [],
    };
    return SettingsPage(
      title: category.title,
      sheet: widget.sheet,
      controller: widget.scrollController,
      // The sheet's only page has Done, not a way back.
      leading: widget.sheet ? const SizedBox.shrink() : null,
      trailing: widget.sheet ? GlassTextButton(label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(context).pop()) : null,
      children: children,
    );
  }
}

/// `BooruServersView`: the servers to search, each with its settings, and Add a Server.
class BooruServersView extends StatefulWidget {
  const BooruServersView({super.key, required this.booru, required this.content});
  final BooruContext booru;
  final ContentEnvironment content;

  @override
  State<BooruServersView> createState() => _BooruServersViewState();
}

class _BooruServersViewState extends State<BooruServersView> {
  BooruContext get _booru => widget.booru;

  @override
  void initState() {
    super.initState();
    _booru.store.addListener(_changed);
  }

  @override
  void dispose() {
    _booru.store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _edit(BooruServer? server) => showWebsiteConnectionEditor(
    context,
    content: widget.content,
    state: _booru.state,
    booru: _booru.store,
    server: server,
    validate: (context, server) => showBooruValidation(context, booru: _booru, server: server),
    cookies: (context, server) => Navigator.of(context).push(
      CupertinoPageRoute<void>(
        builder: (context) => BooruCookiesView(booru: _booru, server: server),
      ),
    ),
    // The account is signed in on the website's own page in a web view, which a computer doesn't have.
    account: BooruAccountSync.shared == null || !AppPlatform.hasWebView ? null : (context, server) => BooruAccountSection(booru: _booru, server: server),
    blacklist: (context, server) => Navigator.of(context).push(
      CupertinoPageRoute<void>(
        builder: (context) => BooruBlacklistView(booru: _booru, server: server),
      ),
    ),
  );

  Future<void> _delete(BooruServer server) async {
    final delete = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Delete Server?')),
        message: Text(L10n.text('This removes the server and its Booru favorites, saved tags, artists, history and blacklist from this device.')),
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (delete != true) return;
    _booru.store.deleteServer(server);
    BooruAccountSync.shared?.accounts.setIdentity(null, server.id);
    BooruAccountSync.shared?.accounts.favorites.remove(server.id, declined: false);
    await BooruBrowserSession.shared.reset(server);
  }

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final row = FormColors.listRow.resolveFrom(context);
    final selected = _booru.store.selectedServerIDs.toSet();
    return SettingsPage(
      title: L10n.text('Servers'),
      children: [
        FormSection(
          rowColor: row,
          header: SettingsTitle(
            L10n.text('Servers'),
            help: L10n.text('Add a supported image website, then select the servers you want to search. Each server keeps its own favorites and filters.'),
          ),
          children: [
            for (final server in _booru.store.servers)
              Dismissible(
                key: ValueKey(server.id),
                direction: DismissDirection.endToStart,
                confirmDismiss: (_) async {
                  await _delete(server);
                  return false;
                },
                background: Container(
                  color: SystemColors.red.resolveFrom(context),
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 16),
                  child: Text(L10n.text('Delete'), style: TegnalType.style(17, color: const Color(0xFFFFFFFF))),
                ),
                child: FormRow(
                  // Safe Mode browses Safebooru alone; the other servers stay, unchosen, until it is off.
                  onTap: _booru.safeMode && !server.isSafebooru ? null : () => _booru.store.toggleServer(server),
                  separatorInset: 48,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    child: Row(
                      children: [
                        Icon(selected.contains(server.id) ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle, size: 22, color: tint),
                        const SizedBox(width: 12),
                        // The address alone: a name that repeats it says nothing more.
                        // The name the app uses for the server everywhere, over its address.
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(server.displayName),
                              if (server.isLocalFolder)
                                Row(
                                  children: [
                                    Icon(CupertinoIcons.folder, size: 13, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                                    const SizedBox(width: 4),
                                    Text(
                                      L10n.text('Folder on This Device'),
                                      style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                                    ),
                                  ],
                                )
                              else
                                Text(
                                  Uri.tryParse(server.baseURL)?.host ?? server.baseURL,
                                  style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                                ),
                            ],
                          ),
                        ),
                        Semantics(
                          button: true,
                          label: '${L10n.text('Edit')} ${server.displayName}',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              // A connected folder offers its own settings in place of a website's.
                              final folder = server.isLocalFolder ? LocalFolders.folderForServer(server) : null;
                              if (folder == null) return _edit(server);
                              LocalFolderSettingsPage.push(
                                context,
                                folderID: folder.id,
                                remove: () {
                                  final current = _booru.store.servers.where((other) => LocalFolders.folderForServer(other)?.id == folder.id).firstOrNull;
                                  if (current != null) _booru.store.deleteServer(current);
                                },
                              );
                            },
                            child: SizedBox(width: 36, height: 36, child: Icon(CupertinoIcons.slider_horizontal_3, size: 20, color: tint)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            FormRow(
              onTap: () => _edit(null),
              child: Row(
                children: [
                  Icon(CupertinoIcons.plus, size: 22, color: tint),
                  const SizedBox(width: 12),
                  Text(L10n.text('Add a Server'), style: TegnalType.style(17, color: tint)),
                ],
              ),
            ),
            FormRow(
              key: const Key('booru.addFolder'),
              onTap: () => LocalFolderConnect.images(context, _booru.store),
              child: Row(
                children: [
                  Icon(CupertinoIcons.folder_badge_plus, size: 22, color: tint),
                  const SizedBox(width: 12),
                  Text(L10n.text('Connect a Folder'), style: TegnalType.style(17, color: tint)),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// `BooruBlacklistView`: one rule per line hides matching images on this server.
class BooruBlacklistView extends StatefulWidget {
  const BooruBlacklistView({super.key, required this.booru, required this.server});
  final BooruContext booru;
  final BooruServer server;

  @override
  State<BooruBlacklistView> createState() => _BooruBlacklistViewState();
}

class _BooruBlacklistViewState extends State<BooruBlacklistView> {
  late final _text = TextEditingController(text: widget.booru.store.blacklist(widget.server.id));

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _save() {
    try {
      widget.booru.store.setBlacklist(_text.text, serverID: widget.server.id);
      Navigator.of(context).pop();
    } on Object catch (error) {
      widget.booru.store.error = '$error';
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    return SettingsPage(
      title: widget.server.displayName,
      trailing: GlassTextButton(label: L10n.text('Save'), prominent: true, onPressed: _save),
      children: [
        FormSection(
          rowColor: row,
          header: SettingsTitle(
            L10n.text('Tag Blacklist'),
            help: L10n.text(
              'Enter one rule per line to hide matching images. You can use a tag, rating:explicit, id:123 or artist:name. Delete a rule to show those images again.',
            ),
          ),
          children: [
            FormRow(
              child: CupertinoTextField.borderless(
                controller: _text,
                minLines: 10,
                maxLines: null,
                padding: EdgeInsets.zero,
                autocorrect: false,
                enableSuggestions: false,
                style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
              ),
            ),
          ],
        ),
        settingsSectionGap,
        FormSection(
          rowColor: row,
          header: Text(L10n.text('Example')),
          children: [
            FormRow(
              child: Text(
                'spoilers\ngore -scenery\nrating:explicit\nartist_*',
                style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context)),
              ),
            ),
          ],
        ),
        ListenableBuilder(
          listenable: AddonRuntime.shared,
          builder: (context, _) => AddonAddedTermsSection(
            title: 'Hidden by Add-ons',
            terms: AddonRuntime.shared.effects.imageExclude,
            mode: AddonMode.images,
            rowColor: row,
            openAddons: () => Navigator.of(context).push(
              CupertinoPageRoute<void>(
                builder: (_) => AddonsView(booru: widget.booru.store, mode: AddonMode.images),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Feeds and thumbnails retry once a server's client check passes (`.booruClientValidated`).
final booruClientValidated = ValueNotifier<(String, int)?>(null);

Future<void> showBooruValidation(BuildContext context, {required BooruContext booru, required BooruServer server, String? initialURL}) => showAppSheet<void>(
  context,
  builder: (context, controller) => BooruValidationView(booru: booru, server: server, initialURL: initialURL),
);

/// `BooruValidationView`: the server's website in a browser of its own, where the person
/// completes any check; its cookies then serve the app's requests to that server.
class BooruValidationView extends StatefulWidget {
  const BooruValidationView({super.key, required this.booru, required this.server, this.initialURL});
  final BooruContext booru;
  final BooruServer server;
  final String? initialURL;

  @override
  State<BooruValidationView> createState() => _BooruValidationViewState();
}

class _BooruValidationViewState extends State<BooruValidationView> {
  late final _state = BooruValidationState(widget.server);
  late final Uri _initial = Uri.parse(BooruBrowserSession.shared.challengePage(widget.server) ?? widget.initialURL ?? widget.server.browsingURL(''));
  WebViewController? _controller;
  Timer? _monitor;

  @override
  void initState() {
    super.initState();
    _state.addListener(_changed);
    _start();
  }

  @override
  void dispose() {
    _monitor?.cancel();
    _state.setActive(false);
    _finish();
    _state.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      // A website without its own background shows the browser's default white page.
      ..setBackgroundColor(const Color(0xFFFFFFFF))
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            // A check's own frames stay in their frames; loading one as the page would leave the check unfinished.
            final decision = BooruValidationState.navigation(Uri.parse(request.url), newWindow: false, mainFrame: request.isMainFrame);
            if (decision == BooruNavigationDecision.loadInPlace) {
              _controller?.loadRequest(Uri.parse(request.url));
              return NavigationDecision.prevent;
            }
            return decision == BooruNavigationDecision.allow ? NavigationDecision.navigate : NavigationDecision.prevent;
          },
          onPageStarted: (_) => _state.didStart(),
          onPageFinished: (url) async {
            final controller = _controller;
            if (controller == null) return;
            _state.didFinish(Uri.tryParse(url), canGoBack: await controller.canGoBack(), canGoForward: await controller.canGoForward());
            _inspect();
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame == false) return;
            final delay = _state.failed(booruWebNetworkError(error));
            final retry = _state.retryURL;
            if (delay != null && retry != null) Timer(delay, () => _controller?.loadRequest(retry));
          },
        ),
      );
    final agent = await controller.getUserAgent();
    if (agent != null) BooruBrowserSession.shared.userAgent = agent;
    _controller = controller;
    _load(_initial);
    _monitor = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!_state.isMonitoring) return;
      await _inspect();
      _state.monitorTick();
    });
  }

  void _load(Uri url) {
    final target = _state.load(url);
    if (widget.booru.fixture) {
      _controller?.loadHtmlString(
        "<html><meta name='viewport' content='width=device-width'><body><h2>Client verification</h2><p>Validation browser is ready.</p></body></html>",
        baseUrl: widget.server.baseURL,
      );
      return;
    }
    // Web views share one proxy setting: image mode's switch decides it before the page loads.
    unawaited(NetworkBypass.useWebFor(BypassMode.image).then((_) => mounted ? _controller?.loadRequest(target) : null));
  }

  /// Turns image mode's Strong Network Security off (or back on, as the help above it says) and
  /// loads the page again through the route that now applies.
  (String, VoidCallback) _networkSwitch() {
    final on = NetworkBypass.isOnFor(BypassMode.image);
    return (
      L10n.text(on ? 'network.secure.off' : 'network.secure.on', [L10n.text(BypassMode.image.titleKey)]),
      () async {
        await NetworkBypass.set(BypassMode.image, !on);
        if (mounted) _load(_initial);
      },
    );
  }

  Future<void> _inspect() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      final url = await controller.currentUrl();
      if (url == null) return;
      // The script is a function body, as WebKit's `callAsyncJavaScript` takes it; Android
      // evaluates plain expressions, so it runs wrapped in a function.
      final result = await controller.runJavaScriptReturningResult('(function(){${BooruBrowserScripts.challenge}})()');
      _state.inspected(Uri.parse(url), result == true || result == 'true' ? true : (result == false || result == 'false' ? false : null));
    } on Object {
      // A page still loading has nothing to inspect yet.
    }
  }

  /// Keeps the website's cookies for the server's requests once its check passed.
  Future<void> _finish() async {
    if (!_state.canAdoptSession) return;
    final server = widget.server;
    final address = _state.address;
    if (address != null) {
      final header = await WebCookies.header(address);
      BooruBrowserSession.shared.importCookieHeader(header, address.toString(), server);
    }
    BooruBrowserSession.shared.clearChallenge(server);
    // The hidden page may have loaded before the check passed; the next request starts a fresh
    // one with the website's new cookies, as iOS adopts the validated page.
    BooruWebTransport.reset(server);
    widget.booru.store.clearGoldRestrictions(serverID: server.id);
    booruClientValidated.value = (server.id, DateTime.now().microsecondsSinceEpoch);
  }

  Future<void> _reset() async {
    final reset = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Reset Cookies?')),
        message: Text(L10n.text('Website cookies and cached website data for this server will be removed. Your favorites and API key are kept.')),
        actions: [
          CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Reset Cookies'))),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (reset != true) return;
    await BooruBrowserSession.shared.reset(widget.server);
    await WebCookies.clear();
    widget.booru.store.clearGoldRestrictions(serverID: widget.server.id);
    _load(_initial);
  }

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final tint = TegnalColors.tint.resolveFrom(context);
    final host = _state.address?.host ?? Uri.tryParse(widget.server.baseURL)?.host ?? widget.server.displayName;
    final controller = _controller;
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Column(
        children: [
          SheetNavigationBar(
            title: L10n.text('Validate Client'),
            leading: GlassIconButton(icon: CupertinoIcons.arrow_clockwise, label: L10n.text('Reload'), onPressed: () => _load(_state.address ?? _initial)),
            trailing: GlassTextButton(label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(context).pop()),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(CupertinoIcons.lock_shield, size: 18, color: tint),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        host,
                        style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  L10n.text('Complete any verification on the website, then tap Done to retry. Cookies are saved for this server.'),
                  style: TegnalType.style(12, color: secondary),
                ),
              ],
            ),
          ),
          if (_state.challengeStalled)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    L10n.text('Verification is taking longer than expected. Reload, or reset this website’s cookies and try again.'),
                    style: TegnalType.style(13, color: TegnalColors.label.resolveFrom(context)),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 16,
                    children: [
                      GestureDetector(
                        onTap: () => _load(_state.address ?? _initial),
                        child: Text(L10n.text('Reload'), style: TegnalType.style(13, color: tint)),
                      ),
                      GestureDetector(
                        onTap: _reset,
                        child: Text(L10n.text('Reset Cookies'), style: TegnalType.style(13, color: SystemColors.red.resolveFrom(context))),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (_state.loading) const Padding(padding: EdgeInsets.all(4), child: CupertinoActivityIndicator()),
          Expanded(
            child: Stack(
              children: [
                if (controller != null) Positioned.fill(child: WebViewWidget(controller: controller)),
                if (_state.error case final error?)
                  Positioned.fill(
                    child: ColoredBox(
                      color: TegnalColors.background.resolveFrom(context),
                      child: Center(
                        child: ContentUnavailable(
                          icon: Symbols.wifiExclamationmark,
                          title: L10n.text('Unable to Load'),
                          message: error,
                          // Under the VPN/bypass help: image mode's own Strong Network Security switch.
                          messageAction: error.contains(ContentError.initialConnectionHelp) ? _networkSwitch() : null,
                          action: (L10n.text('Try Again'), () => _load(_initial)),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The web view's failure as the connection error the client reports.
NetworkError booruWebNetworkError(WebResourceError error) => NetworkError(switch (error.errorType) {
  WebResourceErrorType.hostLookup => NetworkErrorCode.cannotFindHost,
  WebResourceErrorType.timeout => NetworkErrorCode.timedOut,
  WebResourceErrorType.connect => NetworkErrorCode.cannotConnectToHost,
  WebResourceErrorType.failedSslHandshake => NetworkErrorCode.secureConnectionFailed,
  WebResourceErrorType.unsupportedScheme => NetworkErrorCode.unsupportedURL,
  WebResourceErrorType.badUrl => NetworkErrorCode.badURL,
  _ => NetworkErrorCode.networkConnectionLost,
});

/// `BooruCookiesView`: the cookies kept for one server, and Reset Cookies.
class BooruCookiesView extends StatefulWidget {
  const BooruCookiesView({super.key, required this.booru, required this.server});
  final BooruContext booru;
  final BooruServer server;

  @override
  State<BooruCookiesView> createState() => _BooruCookiesViewState();
}

class _BooruCookiesViewState extends State<BooruCookiesView> {
  final _expanded = <int>{};
  bool _resetting = false;

  List<BooruCookie> get _cookies =>
      [...BooruBrowserSession.shared.cookies(widget.server)]..sort((a, b) => a.domain == b.domain ? a.name.compareTo(b.name) : a.domain.compareTo(b.domain));

  Future<void> _reset() async {
    final reset = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Reset Cookies?')),
        message: Text(L10n.text('Website cookies and cached website data for this server will be removed. Your favorites and API key are kept.')),
        actions: [
          CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Reset Cookies'))),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (reset != true) return;
    setState(() => _resetting = true);
    await BooruBrowserSession.shared.reset(widget.server);
    widget.booru.store.clearGoldRestrictions(serverID: widget.server.id);
    if (mounted) setState(() => _resetting = false);
  }

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final row = FormColors.listRow.resolveFrom(context);
    final cookies = _cookies;
    Widget value(String title, String value) => Row(
      children: [
        Text(title),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: TegnalType.style(17, color: secondary),
          ),
        ),
      ],
    );
    return SettingsPage(
      title: L10n.text('Cookies'),
      children: [
        FormSection(
          rowColor: row,
          header: Text(widget.server.displayName),
          footer: Text(L10n.text("Cookies are isolated from manga mode and other Booru servers. Resetting signs you out of this server's validation browser.")),
          children: [
            if (cookies.isEmpty)
              FormRow(
                child: Text(L10n.text('No Cookies'), style: TegnalType.style(17, color: secondary)),
              ),
            for (final (index, cookie) in cookies.indexed) ...[
              FormRow(
                onTap: () => setState(() => _expanded.contains(index) ? _expanded.remove(index) : _expanded.add(index)),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(cookie.name, style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context))),
                          const SizedBox(height: 4),
                          Text(cookie.domain, style: TegnalType.style(12, color: secondary)),
                        ],
                      ),
                    ),
                    AnimatedRotation(
                      turns: _expanded.contains(index) ? 0.25 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Icon(CupertinoIcons.chevron_right, size: 14, color: TegnalColors.tint.resolveFrom(context)),
                    ),
                  ],
                ),
              ),
              if (_expanded.contains(index)) ...[
                FormRow(child: value(L10n.text('Domain'), cookie.domain)),
                FormRow(child: value(L10n.text('Path'), cookie.path)),
                FormRow(
                  child: Text(cookie.value, style: TegnalType.style(12, color: TegnalColors.label.resolveFrom(context))),
                ),
                if (cookie.expiresDate case final date?) FormRow(child: value(L10n.text('Expires'), date.toLocal().toString().split('.').first)),
              ],
            ],
          ],
        ),
        settingsSectionGap,
        FormSection(
          rowColor: row,
          children: [
            FormRow(
              onTap: _resetting ? null : _reset,
              child: Text(
                L10n.text('Reset Cookies'),
                style: TegnalType.style(17, color: SystemColors.red.resolveFrom(context).withValues(alpha: _resetting ? 0.4 : 1)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// `BooruPoolsView`: a server's pools, searchable, each opening its posts in order.
class BooruPoolsView extends StatefulWidget {
  const BooruPoolsView({super.key, required this.booru, required this.server, this.root});
  final BooruContext booru;
  final BooruServer server;

  /// Shown as Comics Mode's Explore, which Safe Mode keeps to Safebooru's pools: the root header
  /// with the mode switch instead of a back button.
  final AppState? root;

  @override
  State<BooruPoolsView> createState() => _BooruPoolsViewState();
}

class _BooruPoolsViewState extends State<BooruPoolsView> {
  final _search = TextEditingController();
  String _query = '';
  List<BooruPool> _pools = [];
  int _page = 0;
  bool _hasMore = true;
  bool _loading = false;
  String? _error;
  int _generation = 0;

  BooruServer get _server => widget.server;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
    _search.addListener(() {
      if (_search.text.isEmpty && _query.isNotEmpty) {
        _query = '';
        _load(reset: true);
      }
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load({required bool reset}) async {
    if (!reset && _loading) return;
    if (reset) {
      _generation++;
      _page = 0;
      _pools = [];
      _hasMore = true;
    }
    final generation = _generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      var scanned = 0;
      do {
        final result = await widget.booru.source.pools(_server, _query, _page);
        if (!mounted || generation != _generation) return;
        final seen = {for (final pool in _pools) pool.id};
        setState(() {
          _pools = [..._pools, ...result.where((pool) => (!pool.hasKnownCount || pool.count > 0) && seen.add(pool.id))];
          _hasMore = result.length >= (_server.engine.usesGelbooruPages ? 25 : 20);
          _page++;
        });
        scanned++;
        if (_pools.isEmpty && _hasMore && scanned < 5) await Future<void>.delayed(const Duration(milliseconds: 250));
      } while (_pools.isEmpty && _hasMore && scanned < 5);
    } on Object catch (error) {
      if (mounted && generation == _generation) setState(() => _error = BooruConnectionMessage.describe(error));
    } finally {
      if (mounted && generation == _generation) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final tint = TegnalColors.tint.resolveFrom(context);
    final row = FormColors.listRow.resolveFrom(context);
    final children = [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: QuietSearchField(
          child: CupertinoSearchTextField(
            controller: _search,
            placeholder: L10n.text(_server.engine.usesGelbooruPages ? 'Pool ID' : 'Search Pools'),
            onSubmitted: (text) {
              _query = text;
              _load(reset: true);
            },
          ),
        ),
      ),
      FormSection(
        rowColor: row,
        children: [
          if (_server.engine.usesGelbooruPages)
            FormRow(
              child: Text(L10n.text('Browse pools or enter a pool ID to open it.'), style: TegnalType.style(13, color: secondary)),
            ),
          for (final pool in _pools)
            FormRow(
              onTap: () => BooruFeedView.push(context, booru: widget.booru, server: _server, pool: pool),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    SizedBox(width: 36, child: Icon(CupertinoIcons.rectangle_stack_fill, size: 26, color: tint)),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            pool.name.replaceAll('_', ' '),
                            maxLines: 2,
                            style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            pool.hasKnownCount || pool.count > 0 ? '#${pool.id} · ${L10n.text('%@ posts', ['${pool.count}'])}' : '#${pool.id}',
                            style: TegnalType.style(12, color: secondary),
                          ),
                          if (pool.description.isNotEmpty) Text(pool.description, maxLines: 2, style: TegnalType.style(12, color: secondary)),
                        ],
                      ),
                    ),
                    Icon(CupertinoIcons.chevron_right, size: 14, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                  ],
                ),
              ),
            ),
          if (_loading)
            const FormRow(child: Center(child: CupertinoActivityIndicator()))
          else if (_error != null) ...[
            FormRow(
              child: Text(_error!, style: TegnalType.style(15, color: secondary)),
            ),
            FormRow(
              onTap: () => _load(reset: true),
              child: Text(L10n.text('Try Again'), style: TegnalType.style(17, color: tint)),
            ),
            if (AppPlatform.hasWebView)
              FormRow(
                onTap: () => showBooruValidation(context, booru: widget.booru, server: _server),
                child: Text(L10n.text('Validate Client'), style: TegnalType.style(17, color: tint)),
              ),
          ] else if (_pools.isEmpty && !_hasMore)
            FormRow(
              child: Text(L10n.text('No Results'), style: TegnalType.style(17, color: secondary)),
            ),
          if (_hasMore && !_loading && _error == null)
            FormRow(
              onTap: () => _load(reset: false),
              child: Text(L10n.text('Load More'), style: TegnalType.style(17, color: tint)),
            ),
        ],
      ),
    ];
    final root = widget.root;
    if (root == null) return SettingsPage(title: L10n.text('Pools'), children: children);
    return ColoredBox(
      color: FormColors.listBackground.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.only(top: rootContentTop(context) + 10, bottom: tabBarClearance(context)),
              children: children,
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: L10n.text('Explore'),
              state: root,
              trailing: BooruServerMenuButton(store: widget.booru.store),
            ),
          ),
        ],
      ),
    );
  }
}

/// `BooruPoolServersView`: pools are browsed one server at a time.
class BooruPoolServersView extends StatelessWidget {
  const BooruPoolServersView({super.key, required this.booru});
  final BooruContext booru;

  @override
  Widget build(BuildContext context) => SettingsPage(
    title: L10n.text('Pools'),
    children: [
      FormSection(
        rowColor: FormColors.listRow.resolveFrom(context),
        children: [
          for (final server in booru.store.selectedServers)
            SettingsLinkRow(
              title: server.displayName,
              symbol: (color) => ServerRackSymbol(color: color),
              onTap: () => Navigator.of(context).push(
                CupertinoPageRoute<void>(
                  builder: (context) => BooruPoolsView(booru: booru, server: server),
                ),
              ),
            ),
        ],
      ),
    ],
  );
}

/// `FolderRulesView(booru:)`: image mode's smart folders.
class BooruFolderRulesPage extends StatefulWidget {
  const BooruFolderRulesPage({super.key, required this.booru});
  final BooruContext booru;

  @override
  State<BooruFolderRulesPage> createState() => _BooruFolderRulesPageState();
}

class _BooruFolderRulesPageState extends State<BooruFolderRulesPage> {
  Future<void> _edit(String? folder) async {
    await showAppSheet<void>(
      context,
      builder: (context, controller) => FolderRuleEditor.existing(library: widget.booru.store, booru: true, folder: folder, scrollController: controller),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.booru.store;
    final rules = store.smartRules();
    final names = {for (final choice in store.folderChoices()) choice.id: choice.name};
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final row = FormColors.listRow.resolveFrom(context);
    final defaults = widget.booru.booruDefaults;
    return SettingsPage(
      title: L10n.text('Smart Folders'),
      trailing: GlassIconToolbarButton(icon: CupertinoIcons.plus, label: L10n.text('Add Smart Folder'), onPressed: () => _edit(null)),
      children: [
        FormSection(
          rowColor: row,
          footer: Text(
            L10n.text('A smart folder files new saves that match its tags. Hold a folder to make it one; smart folders show %@ after their name.', ['✦']),
          ),
          children: [
            SettingsToggleRow(
              title: L10n.text('Use Smart Folders'),
              value: defaults.boolean(LibrarySavePreferences.rulesEnabledKey) ?? true,
              onChanged: (value) => setState(() => defaults.set(LibrarySavePreferences.rulesEnabledKey, value)),
            ),
          ],
        ),
        settingsSectionGap,
        FormSection(
          rowColor: row,
          children: [
            if (rules.isEmpty)
              FormRow(
                child: Text(L10n.text('No smart folders yet.'), style: TegnalType.style(17, color: secondary)),
              ),
            for (final rule in rules)
              FormRow(
                onTap: () => _edit(rule.folder),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(rule.query.replaceAll('_', ' ')),
                    if (rule.excluded.isNotEmpty)
                      Text(L10n.text('Except %@', [rule.excluded.replaceAll('_', ' ')]), style: TegnalType.style(12, color: secondary)),
                    Row(
                      children: [
                        Icon(CupertinoIcons.folder, size: 12, color: secondary),
                        const SizedBox(width: 4),
                        Text(names[rule.folder] ?? '', style: TegnalType.style(12, color: secondary)),
                      ],
                    ),
                    SmartFolderSummaryRow(rule: rule, booru: true, names: names, defaultSources: store.defaultRuleSources()),
                    if (!rule.isActive) Text(L10n.text('Off'), style: TegnalType.style(12, color: secondary)),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// `BooruSavedServersView`: the Tags tab for one server, or a list of the selected servers.
class BooruSavedServersView extends StatelessWidget {
  const BooruSavedServersView({super.key, required this.booru, required this.tags});
  final BooruContext booru;

  /// The Tags screen for a server, pushed or at the root.
  final Widget Function(BuildContext context, BooruServer server, {VoidCallback? onBack}) tags;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: booru.store,
    builder: (context, _) {
      final servers = booru.store.selectedServers;
      if (servers.length == 1) return KeyedSubtree(key: ValueKey(servers.first.id), child: tags(context, servers.first));
      final top = rootContentTop(context);
      return ColoredBox(
        color: FormColors.listBackground.resolveFrom(context),
        child: Stack(
          children: [
            Positioned.fill(
              // Tag study needs no server for its lessons, so it stays reachable with none or several chosen.
              child: ListView(
                padding: EdgeInsets.only(top: top + 35, bottom: tabBarClearance(context)),
                children: [
                  StudyEntrySection(booru: booru),
                  const SizedBox(height: 28),
                  if (servers.isEmpty)
                    const BooruNoSelectionView()
                  else
                    FormSection(
                      rowColor: FormColors.listRow.resolveFrom(context),
                      children: [
                        for (final server in servers)
                          SettingsLinkRow(
                            title: server.displayName,
                            symbol: (color) => ServerRackSymbol(color: color),
                            onTap: () =>
                                Navigator.of(context)
                                    .push(CupertinoPageRoute<void>(builder: (context) => tags(context, server, onBack: () => Navigator.of(context).pop()))),
                          ),
                      ],
                    ),
                ],
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: RootHeader(
                title: L10n.text('Tags'),
                state: booru.state,
                trailing: BooruServerMenuButton(store: booru.store),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// `BooruSafeModeSettings`: the Safe Mode switch, in both modes' settings. While it is on, Saved
/// and Explore keep to Safebooru, whose images are all ages, and Comics Mode browses its pools.
class SafeModeSection extends StatefulWidget {
  const SafeModeSection({super.key, required this.booru, this.rowColor});
  final BooruContext booru;
  final Color? rowColor;

  @override
  State<SafeModeSection> createState() => _SafeModeSectionState();
}

class _SafeModeSectionState extends State<SafeModeSection> {
  @override
  Widget build(BuildContext context) => FormSection(
    prominentHeader: true,
    rowColor: widget.rowColor ?? FormColors.listRow.resolveFrom(context),
    header: Text(L10n.text('Safe Mode')),
    children: [
      SettingsToggleRow(
        title: L10n.text('Safe Mode'),
        help: L10n.text(
          'Turning this on shows only Safebooru, where every image is all ages, in Saved and Explore. Comics Mode browses Safebooru’s pools as it does before a comics website is connected, and saved comics stay hidden. Turning it off brings back your servers and library.',
        ),
        value: widget.booru.safeMode,
        onChanged: (value) => setState(() => widget.booru.safeMode = value),
      ),
    ],
  );
}

/// `SafeModeComicsPlaceholder`: what Comics Mode's library tabs show in Safe Mode. Saved comics
/// come from comics websites, so they stay saved but out of sight, and Explore offers
/// Safebooru's pools instead.
class SafeModeComicsPlaceholder extends StatelessWidget {
  const SafeModeComicsPlaceholder({super.key, required this.state, required this.title});
  final AppState state;
  final String title;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: TegnalColors.background.resolveFrom(context),
    child: Stack(
      children: [
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.only(top: rootContentTop(context), bottom: tabBarClearance(context)),
            child: Center(
              child: SingleChildScrollView(
                child: ContentUnavailable(
                  icon: CupertinoIcons.eye_slash,
                  title: L10n.text('Hidden in Safe Mode'),
                  message: L10n.text('Safe Mode shows only Safebooru. Your saved comics come back when you turn it off in Settings.'),
                  action: (L10n.text('Browse Pools'), () => state.tab = AppTab.works),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: RootHeader(title: L10n.text(title), state: state),
        ),
      ],
    ),
  );
}
