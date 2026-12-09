import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;

import '../../app/app_lock.dart' show AppLock;
import '../../core/booru/booru_models.dart' show BooruImageQuality;
import '../../core/chat/cloud_translation.dart' show CloudTranslationSwitch;
import '../../core/content/gallery_content.dart' show ArtistBrowsing, PreferredWorkLanguage, TagBrowsing;
import '../../core/content/manga_urls.dart' show ContentPreferences;
import '../../core/content/recent_works.dart' show RecentImages, RecentWorks;
import '../../core/support/app_platform.dart';
import '../../core/support/l10n.dart';
import '../../core/support/mode_settings.dart' show AppLanguageSetting, AppTheme, SearchHistoryPreferences;
import '../../core/support/network_bypass.dart' show BypassMode, NetworkBypass;
import '../../core/support/preferences.dart';
import '../../core/support/privacy_settings.dart' show EncryptedDNS, PrivacySettings;
import '../../core/video/video_downloads.dart' show VideoDownloadPreferences, VideoDownloads;
import '../../core/video/video_playback.dart' show VideoPlayback, VideoPreferences, VideoPreviews;
import '../booru/booru_common.dart' show BooruContext;
import '../content/author_runs.dart' show AuthorRuns;
import '../content/feed_title_translation.dart' show FeedTitleTranslation;
import '../content/image_translation.dart' show AITranslationModel, TranslationBackground, TranslationStyle;
import '../content/reader_models.dart';
import '../design/grouped_form.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../home/home_stage.dart';
import '../works/comics_tag_row.dart' show GridColumnsButton;
import 'settings_assistant.dart';
import 'settings_assistant_card.dart';
import 'settings_control.dart';
import 'settings_on_device.dart' show GeminiNanoAssistant;
import 'settings_rows.dart';
import 'settings_split.dart';
import '../design/ios_controls.dart';

export 'settings_control.dart';

/// `SettingsCategory`: the pages Settings is divided into, as the system Settings app divides
/// its own. The top level lists only these, the ones that change the most first.
enum SettingsCategory {
  browsing('Explore & Search', SystemColors.blue),
  viewer('Viewer', SystemColors.orange),
  appearance('Appearance & Layout', SystemColors.indigo),
  language('Language & Translation', SystemColors.teal),
  library('Library & Storage', SystemColors.gray),
  importData('Import Data', SystemColors.cyan),
  taste('Taste Analysis', SystemColors.pink),
  addons('Add-ons', SystemColors.purple),
  start('Start & Safe Mode', SystemColors.green),
  privacy('Privacy & Security', SystemColors.blue),
  network('Network', SystemColors.purple),
  help('Help & About', SystemColors.gray),

  /// Video mode's own page, a row at the top of its Settings.
  playback('Video Playback', SystemColors.orange),

  /// The record of using TEGNAL, a row at the top of every mode's Settings, as Screen Time is in the system's.
  usage('usage.title', SystemColors.indigo);

  const SettingsCategory(this.titleKey, this.tint);
  final String titleKey;
  final CupertinoDynamicColor tint;

  String get title => L10n.text(titleKey);

  /// The white glyph inside the page's tile.
  Widget glyph(double size) => switch (this) {
    SettingsCategory.browsing => Icon(CupertinoIcons.search, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.viewer => Icon(CupertinoIcons.book_fill, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.appearance => Icon(CupertinoIcons.square_grid_2x2_fill, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.language => Icon(CupertinoIcons.t_bubble_fill, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.library => ExternalDriveSymbol(size: size, color: CupertinoColors.white),
    SettingsCategory.importData => Icon(CupertinoIcons.square_arrow_down_fill, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.taste => Icon(CupertinoIcons.sparkles, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.addons => PuzzlePieceSymbol(size: size, color: CupertinoColors.white),
    SettingsCategory.start => Icon(CupertinoIcons.power, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.privacy => Icon(CupertinoIcons.hand_raised_fill, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.network => Icon(CupertinoIcons.globe, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.help => Icon(CupertinoIcons.question, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.playback => Icon(CupertinoIcons.play_rectangle_fill, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
    SettingsCategory.usage => Icon(CupertinoIcons.hourglass, size: size, color: CupertinoColors.white, fontWeight: FontWeight.w600),
  };

  /// Top-level groups, in order: what changes every visit first, help last.
  /// Add-ons sits with the website or servers, above these, since add-ons change what those show.
  static const groups = [
    [browsing, viewer, appearance, language],
    [library, taste],
    [importData],
    [start, privacy, network],
    [help],
  ];

  /// Video mode's pages: only its own and those for the whole app. Image mode's browsing, viewer,
  /// library, taste and add-on pages are not video mode's, so they are not there.
  static const videoGroups = [
    [appearance, language],
    [start, privacy, network],
    [help],
  ];

  static List<List<SettingsCategory>> groupsFor({required bool video}) => video ? videoGroups : groups;

  /// Every page a mode's Settings opens: its groups, with Add-ons (comics and images) or Video Playback (video) and Usage on top.
  static List<SettingsCategory> shown({required bool video}) => [...groupsFor(video: video).expand((group) => group), video ? playback : addons, usage];
}

/// A row that leads with a tile, as the top level of Settings lists its pages.
class SettingsTileRow extends StatelessWidget implements FormSeparatorInset {
  const SettingsTileRow({super.key, required this.title, required this.tile, this.subtitle, this.value, this.onTap, this.chevron = true, this.splitID});
  final String title;

  /// The page this row opens, in a split Settings' list: marked while it shows beside the list.
  final String? splitID;
  final String? subtitle;
  final String? value;
  final Widget tile;
  final VoidCallback? onTap;
  final bool chevron;

  @override
  double get separatorInset => settingsIconInset;

  @override
  Widget build(BuildContext context) {
    final split = SettingsSplit.listOf(context);
    final selected = split != null && splitID != null && split.isShowing(splitID!);
    final white = const Color(0xFFFFFFFF);
    final label = selected ? white : TegnalColors.label.resolveFrom(context);
    final row = FormRow(
      onTap: onTap,
      minHeight: subtitle == null ? 52 : 60,
      separatorInset: separatorInset,
      child: Row(
        children: [
          // Centred 28 pt in, the title at 56 pt, as iOS lays out a `Label` with a tile.
          SizedBox(
            width: 24,
            child: OverflowBox(maxWidth: double.infinity, maxHeight: double.infinity, fit: OverflowBoxFit.deferToChild, child: tile),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: subtitle == null
                ? Text(title, style: TegnalType.style(17, color: label))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: TegnalType.style(17, color: label)),
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        style: TegnalType.style(12, color: selected ? white.withValues(alpha: 0.8) : TegnalColors.secondaryLabel.resolveFrom(context)),
                      ),
                    ],
                  ),
          ),
          if (value != null) ...[
            Text(
              value!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TegnalType.style(17, color: selected ? white.withValues(alpha: 0.8) : TegnalColors.secondaryLabel.resolveFrom(context)),
            ),
            const SizedBox(width: 6),
          ],
          // A split list's page rows are buttons that show their page beside it, without the chevron of a push.
          if (chevron && (split == null || splitID == null))
            Icon(CupertinoIcons.chevron_right, size: 15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
        ],
      ),
    );
    return Semantics(
      button: true,
      selected: split != null && splitID != null ? selected : null,
      child: selected ? SettingsSplitSelection(child: row) : row,
    );
  }
}

/// `SettingsItem`: one setting or page search finds, as in iOS's `SettingsCatalog`, and the Settings Assistant changes
/// when it has a [control].
class SettingsItem {
  const SettingsItem(this.id, this.titleKey, this.category, {this.detailKey, this.keywords = '', this.hint, this.modelTitle, this.control, this.listed = true});
  final String id;
  final String titleKey;
  final SettingsCategory category;

  /// What tells apart settings that share a title, such as each mode's Strong Network Security.
  final String? detailKey;

  /// Extra English words search matches, such as "dark" for the theme.
  final String keywords;

  /// What the setting does, for the assistant, in English.
  final String? hint;

  /// The name the assistant reads, when the screen's name would mislead it.
  final String? modelTitle;

  /// How the assistant changes it; null for a setting only its page changes.
  final SettingsControl? control;

  /// False for a control that only the assistant uses, such as removing a default tag: search leaves it out.
  final bool listed;

  String get title => [L10n.text(titleKey), if (detailKey != null) L10n.text(detailKey!)].join(' · ');

  /// The English title, which search also matches in every language.
  String get englishTitle => [titleKey, ?detailKey].join(' · ');

  /// The English name the assistant reads.
  String get assistantTitle => modelTitle ?? englishTitle;
}

/// `SettingsCatalog`: every setting search and the Settings Assistant know about, for one mode, and the search itself.
/// Ids, hints, model names and allowed values are iOS's (the assistant's prompt on the server is shared); a control
/// reads and writes the store the Settings screen for it uses, so a change shows when its page opens.
abstract final class SettingsCatalog {
  static const _columnSizes = {
    '0': 'automatic',
    '1': '1 column (largest)',
    '2': '2 columns (large)',
    '3': '3 columns (medium)',
    '4': '4 columns (small)',
    '5': '5 columns (smallest)',
  };

  static List<(int, String)> _columns() => [(0, L10n.text('Automatic')), for (var count = 1; count <= 5; count++) (count, '$count')];

  static List<(String, String)> _themes() => [for (final theme in AppTheme.values) (theme.rawValue, L10n.text(theme.title))];

  static List<(String, String)> _appLanguages() => [('system', L10n.text('System Language')), ('en', 'English'), ('ko', '한국어'), ('ja', '日本語')];

  /// Image and video mode's lists take a new grid at once.
  static void _gridChanged() => GridColumnsButton.changes.value++;

  /// The app language, as the Language page sets it: stored, then the strings load again and the app redraws.
  static SettingsItem _appLanguage(Preferences Function(SettingsEnvironment env) store) => SettingsItem(
    'language.app',
    'App Language',
    SettingsCategory.language,
    control: SettingsControl.choice(_appLanguages(), (env) => store(env).string(AppLanguageSetting.key) ?? 'system', (env, value) {
      store(env).set(AppLanguageSetting.key, value);
      unawaited(env.languageChanged?.call());
    }),
  );

  static List<SettingsItem> items({required bool booru, bool video = false}) {
    if (video) return videoItems();
    const b = SettingsCategory.browsing, v = SettingsCategory.viewer, a = SettingsCategory.appearance, l = SettingsCategory.language;
    const lib = SettingsCategory.library;
    Preferences reader(SettingsEnvironment _) => booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults;
    Preferences comics(SettingsEnvironment _) => ReaderPreferences.defaults;
    final languages = [('all', L10n.text('All')), ('korean', L10n.text('Korean')), ('japanese', L10n.text('Japanese')), ('english', L10n.text('English'))];
    final recentImages = RecentImages.shared, recentWorks = RecentWorks.shared;
    return [
      // Explore & Search
      if (AppPlatform.hasWebView)
        SettingsItem(
          'browse.embeddedBrowser',
          'Use Embedded Browser',
          b,
          hint: "open the website itself instead of the app's screens",
          control: booru
              ? SettingsControl.toggle(
                  (env) => env.booru?.useEmbeddedBrowser ?? (ReaderPreferences.booruDefaults.boolean(BooruContext.embeddedBrowserKey) ?? false),
                  (env, value) =>
                      env.booru != null ? env.booru!.useEmbeddedBrowser = value : ReaderPreferences.booruDefaults.set(BooruContext.embeddedBrowserKey, value),
                )
              : SettingsControl.toggle((env) => env.content.useEmbeddedBrowser, (env, value) => env.content.useEmbeddedBrowser = value),
        ),
      if (!booru)
        SettingsItem(
          'browse.informationFirst',
          'Show Work Information Before Reading',
          b,
          hint: 'tapping a work shows its details first instead of opening the viewer',
          control: SettingsControl.stored(comics, MangaThumbnailOpening.preferenceKey, standard: false),
        ),
      SettingsItem(
        'browse.groupsArtists',
        'Group Works by Artist',
        b,
        hint: "one artist's works posted close together show as one swipeable row in Explore; off shows every work as its own card",
        keywords: 'artist run row strip group together feed',
        control: booru
            ? SettingsControl.toggle(
                (env) => env.booru?.groupsArtists ?? (ReaderPreferences.booruDefaults.boolean(AuthorRuns.booruPreferenceKey) ?? true),
                (env, value) =>
                    env.booru != null ? env.booru!.groupsArtists = value : ReaderPreferences.booruDefaults.set(AuthorRuns.booruPreferenceKey, value),
              )
            : SettingsControl.toggle((env) => env.content.groupsArtists, (env, value) => env.content.groupsArtists = value),
      ),
      SettingsItem(
        'browse.groupsUnknownArtists',
        'Group Unknown Artists Together',
        b,
        hint: 'works that name no artist also show as one row in Explore; only while Group Works by Artist is on; their artists often differ',
        keywords: 'unknown artist no artist anonymous run row group together',
        control: booru
            ? SettingsControl.toggle(
                (env) => env.booru?.groupsUnknownArtists ?? (ReaderPreferences.booruDefaults.boolean(AuthorRuns.booruUnknownPreferenceKey) ?? false),
                (env, value) => env.booru != null
                    ? env.booru!.groupsUnknownArtists = value
                    : ReaderPreferences.booruDefaults.set(AuthorRuns.booruUnknownPreferenceKey, value),
              )
            : SettingsControl.toggle((env) => env.content.groupsUnknownArtists, (env, value) => env.content.groupsUnknownArtists = value),
      ),
      const SettingsItem('browse.thumbnailGestures', 'Thumbnail Gestures', b),
      for (final gesture in ThumbnailGesture.values)
        SettingsItem(
          'browse.gesture.${gesture.name}',
          'Thumbnail Gestures',
          b,
          detailKey: switch (gesture) {
            ThumbnailGesture.tap => 'Tap',
            ThumbnailGesture.doubleTap => 'Double Tap',
            ThumbnailGesture.hold => 'Touch and Hold',
          },
          hint: 'what a thumbnail in Explore does on this gesture',
          control: SettingsControl.choice(
            [for (final action in gesture.choices(booru: booru)) (action.name, action.title)],
            (env) => gesture.action(booru: booru).name,
            (env, value) => gesture.choose(ThumbnailAction.values.byName(value), booru: booru),
          ),
          listed: false,
        ),
      if (booru) const SettingsItem('browse.blacklist', 'Tag Blacklist', b, keywords: 'block hide tag filter'),
      if (!booru) ...[
        SettingsItem(
          'search.languageExceptions',
          'Allow Language Filter Exceptions',
          b,
          hint: 'Game CG, Artist CG and Image Set ignore the language filter',
          control: SettingsControl.toggle(
            (env) => env.content.allowsMangaLanguageExceptions,
            (env, value) => env.content.allowsMangaLanguageExceptions = value,
          ),
        ),
        SettingsItem(
          'search.requireTags',
          'Default Tags',
          b,
          hint: 'add tags that every search and Explore must match',
          keywords: 'filter include',
          control: SettingsControl.tagList((env) => env.content.defaultTags, (env, value) => env.content.defaultTags = value, adding: true),
        ),
        SettingsItem(
          'search.stopRequiringTags',
          'Default Tags',
          b,
          detailKey: 'Remove',
          hint: 'remove tags from the default tags',
          control: SettingsControl.tagList((env) => env.content.defaultTags, (env, value) => env.content.defaultTags = value, adding: false),
          listed: false,
        ),
        SettingsItem(
          'search.hideTags',
          'Default Excluded Tags',
          b,
          hint: 'hide works with these tags or artists from Explore and every search',
          keywords: 'block hide blacklist filter artist',
          control: SettingsControl.tagList((env) => env.content.defaultExcludedTags, (env, value) => env.content.defaultExcludedTags = value, adding: true),
        ),
        SettingsItem(
          'search.showHiddenTags',
          'Default Excluded Tags',
          b,
          detailKey: 'Remove',
          hint: 'show works with these tags again',
          control: SettingsControl.tagList((env) => env.content.defaultExcludedTags, (env, value) => env.content.defaultExcludedTags = value, adding: false),
          listed: false,
        ),
      ],
      SettingsItem(
        'search.rememberHistory',
        'Remember Search History',
        b,
        control: SettingsControl.stored(reader, SearchHistoryPreferences.rememberKey(booru: booru), standard: true),
      ),
      SettingsItem(
        'search.keepHistory',
        'Keep History',
        b,
        hint: 'days search history is kept, 0 keeps it always',
        control: SettingsControl.storedIntChoice(
          reader,
          SearchHistoryPreferences.retentionKey,
          standard: 0,
          options: [(3, L10n.text('3 Days')), (7, L10n.text('7 Days')), (30, L10n.text('30 Days')), (0, L10n.text('Always'))],
        ),
      ),
      SettingsItem('browse.recent', booru ? 'Recently Opened Images' : 'Recently Opened Works', b, keywords: 'recent history'),
      SettingsItem(
        'browse.recentInSaved',
        'Show as Folder in Saved',
        b,
        hint: 'show recently opened works as a folder in Saved',
        control: switch ((booru, recentImages, recentWorks)) {
          (true, final images?, _) => SettingsControl.toggle((_) => images.showsInSaved, (_, value) => images.setShowsInSaved(value)),
          (false, _, final works?) => SettingsControl.toggle((_) => works.showsInSaved, (_, value) => works.setShowsInSaved(value)),
          _ => null,
        },
      ),
      // Viewer
      if (!booru) ...[
        SettingsItem(
          'reader.resume',
          'When Reopening a Work',
          v,
          control: SettingsControl.storedChoice(
            comics,
            ReaderSettingKeys.resumeBehavior,
            standard: ReaderResumeBehavior.ask.rawValue,
            options: [for (final behavior in ReaderResumeBehavior.values) (behavior.rawValue, behavior.title)],
          ),
        ),
        SettingsItem(
          'reader.mode',
          'Reading Mode',
          v,
          hint: 'how pages move',
          keywords: 'scroll webtoon vertical',
          control:
              SettingsControl.storedChoice(
                comics,
                ReaderSettingKeys.mode,
                standard: ReaderMode.horizontal.rawValue,
                options: [for (final mode in ReaderMode.values) (mode.rawValue, mode.title)],
              ).named({
                ReaderMode.horizontal.rawValue: 'sidewaysPages',
                ReaderMode.vertical.rawValue: 'upDownPages',
                ReaderMode.continuous.rawValue: 'webtoonScroll',
              }),
        ),
        SettingsItem(
          'reader.backSwipe',
          'Swipe Right to Go Back',
          v,
          hint: 'continuous scroll only',
          control: SettingsControl.stored(comics, ReaderSettingKeys.continuousBackSwipe, standard: false),
        ),
        SettingsItem(
          'reader.workSwipe',
          'Swipe Left or Right to Change Works',
          v,
          hint: 'continuous scroll only',
          control: SettingsControl.stored(comics, ReaderSettingKeys.continuousWorkSwipe, standard: false),
        ),
        SettingsItem(
          'reader.informationSwipe',
          'Swipe Up for Work Information',
          v,
          hint: 'continuous scroll only',
          control: SettingsControl.stored(comics, ReaderSettingKeys.continuousPreviewSwipe, standard: false),
        ),
        SettingsItem(
          'reader.pages',
          'Pages per View',
          v,
          hint: '0 is automatic: two pages side by side on wide screens',
          keywords: 'spread two pages',
          control: SettingsControl.storedIntChoice(
            comics,
            ReaderLayout.pagesKey,
            standard: ReaderLayout.automatic,
            options: [
              (ReaderLayout.automatic, L10n.text('Automatic')),
              for (var count = 1; count <= 4; count++) (count, L10n.text('Pages: %@', ['$count'])),
            ],
          ),
        ),
      ],
      SettingsItem(
        'reader.rtl',
        'Read Right to Left',
        v,
        hint: 'manga order',
        keywords: 'manga direction rtl',
        control: SettingsControl.stored(reader, ReaderSettingKeys.rtl, standard: false),
      ),
      SettingsItem(
        'reader.tapNavigation',
        'Tap the Sides to Turn Pages',
        v,
        control: SettingsControl.stored(reader, ReaderSettingKeys.tapNavigation, standard: true),
      ),
      SettingsItem(
        'reader.doubleTapZoom',
        'Double Tap to Zoom',
        v,
        control: SettingsControl.stored(reader, ReaderPreferences.doubleTapZoomKey, standard: true, after: (_) => ViewerGesture.changes.value++),
      ),
      const SettingsItem('reader.gestures', 'Gestures in the Viewer', v, keywords: 'hold long press two fingers double tap'),
      // The double tap stays with Double Tap to Zoom above, which it follows.
      for (final gesture in [ViewerGesture.hold, ViewerGesture.twoFingerTap])
        SettingsItem(
          'reader.gesture.${gesture.name}',
          'Gestures in the Viewer',
          v,
          detailKey: gesture == ViewerGesture.hold ? 'Touch and Hold' : 'Two-Finger Tap',
          hint: 'what this gesture does on a page in the viewer',
          control: SettingsControl.choice(
            [for (final action in gesture.choices(booru: booru)) (action.name, action.title)],
            (env) => gesture.action(booru: booru).name,
            (env, value) => gesture.choose(ViewerAction.values.byName(value), booru: booru),
          ),
          listed: false,
        ),
      if (booru) ...[
        SettingsItem('reader.notes', 'Show Notes on Images', v, control: SettingsControl.stored(reader, ReaderSettingKeys.showNotes, standard: true)),
        SettingsItem(
          'reader.imageQuality',
          'Image Quality',
          v,
          hint: 'how large pictures load in the viewer: automatic is the site\'s sample, low saves data, high/highest full size, original the uploaded file',
          keywords: 'original full size resolution sample data cellular reduce smaller',
          control: SettingsControl.choice(
            [for (final level in BooruImageQuality.values) (level.rawValue, level.title)],
            (env) => BooruImageQuality.stored(reader(env), BooruImageQuality.viewerKey).rawValue,
            (env, value) => reader(env).set(BooruImageQuality.viewerKey, value),
          ),
        ),
      ],
      SettingsItem('reader.bottomMenu', 'Show Quick Menu at Bottom', v, control: SettingsControl.stored(reader, ReaderSettingKeys.bottomMenu, standard: false)),
      SettingsItem('reader.pageNumber', 'Show Page Number', v, control: SettingsControl.stored(reader, ReaderSettingKeys.pageNumber, standard: false)),
      if (!booru)
        SettingsItem(
          'reader.versionBanner',
          'Preferred Language Version Banner',
          v,
          control: SettingsControl.stored(comics, ReaderPreferences.versionBannerKey, standard: true),
        ),
      SettingsItem(
        'reader.keepAwake',
        'Keep Screen Awake While Reading',
        v,
        keywords: 'sleep lock',
        control: SettingsControl.stored(reader, ReaderSettingKeys.keepAwake, standard: true),
      ),
      SettingsItem(
        'reader.dimming',
        'Dim Screen',
        v,
        hint: 'percent darker, 0 is off',
        keywords: 'brightness dark night',
        control: SettingsControl.number(
          0,
          65,
          (env) => (((reader(env).object(ReaderSettingKeys.dimming) as num?)?.toDouble() ?? 0) * 100).round(),
          (env, value) => reader(env).set(ReaderSettingKeys.dimming, value / 100),
        ),
      ),
      SettingsItem(
        'reader.autoAdvance',
        'Auto Advance',
        v,
        hint: 'turns pages by itself',
        keywords: 'slideshow automatic',
        control: SettingsControl.stored(reader, ReaderSettingKeys.autoAdvance, standard: false),
      ),
      SettingsItem(
        'reader.autoSeconds',
        'Auto Advance',
        v,
        detailKey: 'Seconds',
        hint: 'seconds between pages',
        control: SettingsControl.number(
          2,
          120,
          (env) => ((reader(env).object(ReaderSettingKeys.autoSeconds) as num?)?.toDouble() ?? 10).toInt(),
          (env, value) => reader(env).set(ReaderSettingKeys.autoSeconds, value.toDouble()),
        ),
        listed: false,
      ),
      if (!booru)
        SettingsItem(
          'reader.prefetch',
          'Prefetch Pages',
          v,
          hint: 'pages loaded ahead, 0 is off',
          keywords: 'preload data',
          control: SettingsControl.storedIntChoice(
            comics,
            ReaderSettingKeys.prefetch,
            standard: 3,
            options: [(0, L10n.text('Off')), (2, L10n.text('2 Pages')), (3, L10n.text('3 Pages')), (5, L10n.text('5 Pages'))],
          ),
        ),
      const SettingsItem('reader.guide', 'Reader Guide', v, keywords: 'help gestures tutorial'),
      // Appearance & Layout
      SettingsItem(
        'appearance.theme',
        'Appearance',
        a,
        keywords: 'theme dark light mode color',
        control: SettingsControl.choice(
          _themes(),
          (env) => (booru ? env.booruBrowser : env.browser).string(AppTheme.key(booru: booru)) ?? AppTheme.dark.rawValue,
          (env, value) {
            (booru ? env.booruBrowser : env.browser).set(AppTheme.key(booru: booru), value);
            if (booru) _gridChanged();
            env.appearanceChanged?.call();
          },
        ),
      ),
      SettingsItem(
        'appearance.thumbnailSize',
        'Grid Columns',
        a,
        hint: 'how many thumbnails per row',
        keywords: 'size thumbnail bigger smaller',
        modelTitle: 'Thumbnail Size (Grid Columns)',
        control: booru
            ? _booruColumns('booru.grid_columns')
            : SettingsControl.intChoice(
                _columns(),
                (env) => env.content.mangaColumns,
                (env, value) => env.content.mangaColumns = value,
              ).named({..._columnSizes, '1': '1 column (tag list)'}),
      ),
      SettingsItem(
        'appearance.folderSize',
        'Folder Columns',
        a,
        hint: 'how many folders per row',
        modelTitle: 'Folder Size (Folder Columns)',
        control: booru
            ? _booruColumns('booru.folder_columns')
            : SettingsControl.intChoice(
                _columns(),
                (env) => env.content.mangaFolderColumns,
                (env, value) => env.content.mangaFolderColumns = value,
              ).named(_columnSizes),
      ),
      SettingsItem(
        'appearance.noSpacing',
        'Show Without Spacing',
        a,
        hint: 'no gaps between thumbnails',
        keywords: 'padding gap margin',
        control: booru
            ? SettingsControl.stored((env) => env.booruBrowser, 'booru.grid.noPadding', standard: false, after: (_) => _gridChanged())
            : SettingsControl.toggle((env) => env.content.mangaRemovesGridPadding, (env, value) => env.content.mangaRemovesGridPadding = value),
      ),
      if (booru) ...[
        SettingsItem(
          'appearance.fitThumbnails',
          'Fit Entire Thumbnails',
          a,
          hint: 'show whole images instead of cropping them',
          keywords: 'crop',
          control: SettingsControl.stored(reader, 'booru.fitThumbnails', standard: false),
        ),
        SettingsItem(
          'appearance.thumbnailQuality',
          'Thumbnail Quality',
          a,
          hint: 'how large grid thumbnails load: automatic and low are the site\'s thumbnails, high/highest larger pictures with more data',
          keywords: 'grid preview resolution sharp blurry data',
          control: SettingsControl.choice(
            [for (final level in BooruImageQuality.thumbnailLevels) (level.rawValue, level.title)],
            (env) => BooruImageQuality.stored(reader(env), BooruImageQuality.thumbnailKey).rawValue,
            (env, value) => reader(env).set(BooruImageQuality.thumbnailKey, value),
          ),
        ),
      ],
      if (!booru) ...[
        SettingsItem(
          'appearance.previewColumns',
          'Preview Columns',
          a,
          hint: 'page preview columns in work information, 0 is twice the grid',
          control: SettingsControl.intChoice(
            [(0, L10n.text('Automatic (2× Grid)')), for (var count = 1; count <= 10; count++) (count, '$count')],
            (env) => env.content.mangaPreviewColumns,
            (env, value) => env.content.mangaPreviewColumns = value,
          ),
        ),
        SettingsItem(
          'appearance.previewRows',
          'Preview Rows per Page',
          a,
          control: SettingsControl.intChoice(
            [for (var count = 1; count <= 10; count++) (count, '$count')],
            (env) => env.content.mangaPreviewRows,
            (env, value) => env.content.mangaPreviewRows = value,
          ),
        ),
        SettingsItem(
          'appearance.titles',
          'Show Work Titles',
          a,
          control: SettingsControl.toggle((env) => env.content.showsMangaTitles, (env, value) => env.content.showsMangaTitles = value),
        ),
        SettingsItem(
          'appearance.artists',
          'Show Work Artists',
          a,
          control: SettingsControl.toggle((env) => env.content.showsMangaArtists, (env, value) => env.content.showsMangaArtists = value),
        ),
        SettingsItem(
          'appearance.categories',
          'Show Work Categories',
          a,
          control: SettingsControl.toggle((env) => env.content.showsMangaCategories, (env, value) => env.content.showsMangaCategories = value),
        ),
        SettingsItem(
          'appearance.legacySingleColumn',
          'Use Legacy 1 Column',
          a,
          hint: 'one column shows large covers instead of the tag list',
          keywords: 'single column tags list',
          control: SettingsControl.toggle((env) => env.content.mangaUsesLegacySingleColumn, (env, value) => env.content.mangaUsesLegacySingleColumn = value),
        ),
      ],
      // Language & Translation
      _appLanguage((env) => booru ? env.booruBrowser : env.browser),
      if (!booru) ...[
        SettingsItem(
          'language.preferred',
          'Preferred Language',
          l,
          hint: 'the version of a work the viewer offers',
          control: SettingsControl.storedChoice(
            comics,
            PreferredWorkLanguage.key,
            standard: 'system',
            options: [('system', L10n.text('System Language')), ...languages.skip(1)],
          ),
        ),
        SettingsItem(
          'language.artistWorks',
          'Artist Works Language',
          l,
          control: SettingsControl.storedChoice(comics, ArtistBrowsing.preferenceKey, standard: 'all', options: languages),
        ),
        SettingsItem(
          'language.tagWorks',
          'Tag Works Language',
          l,
          control: SettingsControl.storedChoice(comics, TagBrowsing.preferenceKey, standard: 'all', options: languages),
        ),
      ],
      // The viewers' translation, on this page since it left the viewer's settings. Computers translate nothing.
      if (AppPlatform.hasImageTranslation)
        SettingsItem(
          'translation.cloud',
          'Claude AI Translation',
          l,
          hint: 'on: AI translation sends page text to TEGNAL\'s translation server and Claude; off: nothing is sent there and the device translates',
          keywords: 'translate ai claude anthropic server privacy cloud',
          control: SettingsControl.toggle((_) => CloudTranslationSwitch.isOn, (_, value) => CloudTranslationSwitch.isOn = value),
        ),
      if (AppPlatform.hasImageTranslation && !booru)
        SettingsItem(
          'translation.method',
          'Translation Method',
          l,
          hint: 'AI or standard translation',
          keywords: 'translate ai',
          control: SettingsControl.choice(
            [('ai', L10n.text('AI Translation')), ('standard', L10n.text('Standard Translation'))],
            (_) => ReaderPreferences.continuousTranslation ? 'ai' : 'standard',
            (_, value) {
              // AI translation turns on only where it can run, as the Language page allows.
              if (value == 'ai' && !AITranslationModel.usable) return;
              ReaderPreferences.defaults.set(ReaderPreferences.continuousTranslationKey, value == 'ai');
            },
          ),
        ),
      if (AppPlatform.hasImageTranslation) const SettingsItem('language.translation', 'Translation Language', l, keywords: 'translate'),
      if (AppPlatform.hasImageTranslation) ...[
        const SettingsItem('translation.ai', 'AI Translation', l, keywords: 'translate pages api key deepl chatgpt gemini'),
        const SettingsItem('translation.comicText', 'Comic Text Recognition', l, keywords: 'translate ocr japanese model'),
        SettingsItem(
          'translation.effects',
          'Leave Sound Effects Untranslated',
          l,
          keywords: 'translate effect onomatopoeia',
          control: SettingsControl.stored(reader, TranslationStyle.effectsKey, standard: true),
        ),
        SettingsItem(
          'translation.background',
          'Text Background',
          l,
          keywords: 'translate color background',
          control: SettingsControl.storedChoice(
            reader,
            TranslationStyle.backgroundKey,
            standard: TranslationBackground.white.name,
            options: [for (final background in TranslationBackground.values) (background.name, L10n.text(background.title))],
          ),
        ),
      ],
      if (!booru && AppPlatform.hasImageTranslation)
        SettingsItem(
          'language.feedTitles',
          'Translate Titles in Lists',
          l,
          hint: 'translates work titles in Explore, search and Saved on this device',
          keywords: 'translate title feed list',
          control: SettingsControl.toggle((_) => FeedTitleTranslation.isOn(video: false), (_, value) => FeedTitleTranslation.setOn(value, video: false)),
        ),
      // Library & Storage
      const SettingsItem('library.downloads', 'Downloads', lib, keywords: 'download offline'),
      if (!booru) const SettingsItem('library.defaultFolder', 'Default Save Folder', lib, keywords: 'folder save'),
      const SettingsItem('library.smartFolders', 'Smart Folders', lib, keywords: 'folder rule automatic'),
      const SettingsItem('library.management', 'Library Management', lib, keywords: 'backup export sync drive'),
      const SettingsItem('library.duplicates', 'Clean Up Duplicates', lib, keywords: 'duplicate'),
      const SettingsItem('library.classify', 'Classify into Folders', lib, keywords: 'folder organize'),
      SettingsItem('library.cache', booru ? 'Clear Image Cache' : 'Image Cache', lib, keywords: 'cache storage space'),
      if (AppPlatform.hasDriveSync) const SettingsItem('library.sync', 'Google Drive', lib, keywords: 'sync backup cloud'),
      const SettingsItem(
        'import.data',
        'Import Data',
        SettingsCategory.importData,
        keywords: 'import migrate move other app another viewer comics image backup file',
      ),
      const SettingsItem('taste', 'Taste Analysis', SettingsCategory.taste, keywords: 'recommendation'),
      const SettingsItem('addons', 'Add-ons', SettingsCategory.addons, keywords: 'addon plugin extension'),
      ..._appItems(),
    ];
  }

  /// Image or video mode's columns, under [key] in their store; open lists take them at once.
  static SettingsControl _booruColumns(String key) => SettingsControl.intChoice(_columns(), (env) => env.booruBrowser.integer(key).clamp(0, 5), (env, value) {
    env.booruBrowser.set(key, value);
    _gridChanged();
  }).named(_columnSizes);

  /// Video mode's own list: its playback page, its appearance and language, and the pages for the
  /// whole app. Nothing of image mode's is in it, so asking in video mode changes only video mode and the app.
  static List<SettingsItem> videoItems() {
    const p = SettingsCategory.playback, a = SettingsCategory.appearance, l = SettingsCategory.language;
    final qualities = [
      for (final height in [1080, 720, 480, 240]) (height, '${height}p'),
    ];
    return [
      // Video Playback
      SettingsItem(
        'playback.muted',
        'Start Without Sound',
        p,
        keywords: 'mute sound audio',
        control: SettingsControl.toggle((_) => VideoPlayback.shared.isMuted, (_, value) => VideoPlayback.shared.isMuted = value),
      ),
      SettingsItem(
        'playback.quality',
        'Picture Quality',
        p,
        hint: '0 is automatic',
        keywords: 'resolution data',
        control: SettingsControl.intChoice(
          [(0, L10n.text('Automatic')), ...qualities],
          (_) => VideoPreferences.quality,
          (_, value) => VideoPreferences.quality = value,
        ),
      ),
      SettingsItem(
        'playback.skip',
        'Double-Tap Skips',
        p,
        hint: 'seconds',
        keywords: 'seek forward back',
        control: SettingsControl.intChoice(
          [
            for (final seconds in [5, 10, 15, 30]) (seconds, L10n.text('%@ seconds', ['$seconds'])),
          ],
          (_) => VideoPreferences.skipSeconds,
          (_, value) => VideoPreferences.skipSeconds = value,
        ),
      ),
      SettingsItem(
        'playback.next',
        'Play the Next Video',
        p,
        keywords: 'autoplay continue',
        control: SettingsControl.toggle((_) => VideoPreferences.autoplaysNext, (_, value) => VideoPreferences.autoplaysNext = value),
      ),
      if (AppPlatform.hasPictureInPicture)
        SettingsItem(
          'playback.pip',
          'Picture in Picture',
          p,
          keywords: 'pip floating window',
          control: SettingsControl.toggle((_) => VideoPreferences.pictureInPicture, (_, value) => VideoPreferences.pictureInPicture = value),
        ),
      SettingsItem(
        'playback.previews',
        'Preview Clips',
        p,
        keywords: 'preview autoplay data',
        control: SettingsControl.choice(
          [
            (VideoPreviews.always.name, L10n.text('video.always')),
            (VideoPreviews.wifi.name, L10n.text('Wi-Fi Only')),
            (VideoPreviews.never.name, L10n.text('Never')),
          ],
          (_) => VideoPreferences.previews.name,
          (_, value) => VideoPreferences.previews = VideoPreviews.values.byName(value),
        ),
      ),
      SettingsItem(
        'playback.recent',
        'Show Recent Videos in Saved',
        p,
        keywords: 'recent history',
        control: SettingsControl.toggle((_) => VideoPreferences.showsRecentInSaved, (_, value) => VideoPreferences.showsRecentInSaved = value),
      ),
      const SettingsItem('playback.gestures', 'Thumbnail Gestures', p, keywords: 'double tap hold'),
      SettingsItem(
        'playback.downloadQuality',
        'video.download.quality',
        p,
        keywords: 'download offline',
        modelTitle: 'Download Quality',
        control: SettingsControl.intChoice(qualities, (_) => VideoDownloadPreferences.quality, (_, value) => VideoDownloadPreferences.quality = value),
      ),
      SettingsItem(
        'playback.downloadWiFi',
        'video.download.wifi',
        p,
        keywords: 'download wifi cellular',
        modelTitle: 'Download Only on Wi-Fi',
        control: SettingsControl.toggle((_) => VideoDownloadPreferences.onWiFiOnly, (_, value) {
          VideoDownloadPreferences.onWiFiOnly = value;
          VideoDownloads.shared.run();
        }),
      ),
      // Appearance & Layout: video mode's own, apart from image mode's.
      SettingsItem(
        'appearance.theme',
        'Appearance',
        a,
        keywords: 'theme dark light mode color',
        control: SettingsControl.choice(_themes(), (env) => AppTheme.storedVideoValue(env.booruBrowser), (env, value) {
          env.booruBrowser.set(AppTheme.videoKey, value);
          _gridChanged();
          env.appearanceChanged?.call();
        }),
      ),
      SettingsItem(
        'appearance.thumbnailSize',
        'Grid Columns',
        a,
        hint: 'how many videos per row',
        keywords: 'size thumbnail bigger smaller',
        modelTitle: 'Thumbnail Size (Grid Columns)',
        control: _booruColumns('video.grid_columns'),
      ),
      SettingsItem(
        'appearance.folderSize',
        'Folder Columns',
        a,
        hint: 'how many folders per row',
        modelTitle: 'Folder Size (Folder Columns)',
        control: _booruColumns('video.folder_columns'),
      ),
      SettingsItem(
        'appearance.noSpacing',
        'Show Without Spacing',
        a,
        hint: 'no gaps between thumbnails',
        keywords: 'padding gap margin',
        control: SettingsControl.stored((env) => env.booruBrowser, 'video.grid.noPadding', standard: false, after: (_) => _gridChanged()),
      ),
      // Language & Translation
      _appLanguage((env) => env.booruBrowser),
      if (AppPlatform.hasImageTranslation) ...[
        const SettingsItem('language.translation', 'Translation Language', l, keywords: 'translate'),
        SettingsItem(
          'language.feedTitles',
          'Translate Titles in Lists',
          l,
          hint: 'translates video titles in Explore, search and Saved on this device',
          keywords: 'translate title feed list',
          control: SettingsControl.toggle((_) => FeedTitleTranslation.isOn(video: true), (_, value) => FeedTitleTranslation.setOn(value, video: true)),
        ),
      ],
      ..._appItems(),
    ];
  }

  /// The pages every mode shares, since they belong to the whole app.
  static List<SettingsItem> _appItems() {
    const s = SettingsCategory.start, p = SettingsCategory.privacy, n = SettingsCategory.network, h = SettingsCategory.help;
    return [
      // Start & Safe Mode
      SettingsItem(
        'start.safeMode',
        'Safe Mode',
        s,
        hint: 'shows only all-ages images from Safebooru and hides the library',
        keywords: 'safe kids sfw',
        control: SettingsControl.toggle(
          (env) => env.booru?.safeMode ?? (env.browser.boolean('booru.safeMode') ?? false),
          (env, value) => env.booru?.safeMode = value,
        ),
      ),
      // One Censor covers every mode, so every mode's search finds it.
      if (AppPlatform.hasCensorModels)
        const SettingsItem(
          'start.censor',
          'Censor',
          s,
          hint: 'covers explicit parts of images with a mosaic, blur or black bar',
          keywords: 'mosaic blur censor nsfw hide cover',
        ),
      SettingsItem(
        'start.learning',
        'Open in Learning Mode',
        s,
        hint: 'the app opens into learning mode',
        control: SettingsControl.toggle((_) => HomeStage.shared.startsLearning, (_, value) => HomeStage.shared.startsLearning = value),
      ),
      SettingsItem(
        'start.viewing',
        'Open in Viewing Mode',
        s,
        hint: 'the app skips the opening scene into the library',
        control: SettingsControl.toggle((_) => HomeStage.shared.startsInLibrary, (_, value) => HomeStage.shared.startsInLibrary = value),
      ),
      // Privacy & Security
      SettingsItem(
        'privacy.incognito',
        'Incognito Mode',
        p,
        hint: 'opened works and searches are not recorded',
        keywords: 'private history',
        control: SettingsControl.toggle((_) => PrivacySettings.isIncognito, (_, value) => PrivacySettings.setIncognito(value)),
      ),
      // Android's secure window flag; a computer's Privacy & Security page has no such switch.
      if (AppLock.isAvailable)
        SettingsItem(
          'privacy.capture',
          'Hide During Screen Recording',
          p,
          keywords: 'screenshot mirror',
          control: SettingsControl.stored(
            (_) => ContentPreferences.defaults,
            PrivacySettings.screenProtectionKey,
            standard: false,
            after: (_) => AppLock.applyScreenProtection(),
          ),
        ),
      for (final mode in BypassMode.values)
        SettingsItem(
          'network.bypass.${mode.name}',
          'Strong Network Security',
          n,
          detailKey: mode.titleKey,
          hint: "${mode.name} mode's websites the network blocks connect without a separate VPN or bypass app",
          keywords: 'network block bypass filtering sni vpn https unicorn ${mode.name}',
          control: SettingsControl.toggle((_) => NetworkBypass.isOnFor(mode), (_, value) => unawaited(NetworkBypass.set(mode, value))),
        ),
      SettingsItem(
        'network.dns',
        'Encrypted DNS',
        n,
        keywords: 'network dns',
        control: SettingsControl.choice([for (final choice in EncryptedDNS.choices) (choice.name, choice.title)], (_) => EncryptedDNS.current.name, (_, value) {
          if (!EncryptedDNS.choices.any((choice) => choice.name == value)) return;
          ContentPreferences.defaults.set(PrivacySettings.encryptedDNSKey, value);
        }),
      ),
      // Help & About
      const SettingsItem('help.onboarding', 'Replay Onboarding', h, keywords: 'tutorial'),
      const SettingsItem('help.privacyPolicy', 'Privacy Policy', h),
      const SettingsItem('help.licenses', 'Open Source Licenses', h),
      const SettingsItem('help.reset', 'Reset Settings to Defaults', h, keywords: 'reset default'),
      const SettingsItem(
        'usage',
        'usage.title',
        SettingsCategory.usage,
        keywords: 'usage screen time statistics stats history activity streak days record dashboard',
      ),
    ];
  }

  /// Settings whose title, page or keywords contain every word of the query: a title starting
  /// with the query first, then one holding it whole, then the rest in page order. Controls only the assistant uses
  /// are not listed.
  static List<SettingsItem> search(String query, List<SettingsItem> items) {
    final words = fold(query).split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList();
    if (words.isEmpty) return const [];
    final matches = items.where((item) {
      if (!item.listed) return false;
      final text = fold([item.title, item.englishTitle, item.category.title, item.category.titleKey, item.keywords].join(' '));
      // Korean and Japanese are often typed without the spaces a title has.
      final compact = text.replaceAll(' ', '');
      return words.every((word) => text.contains(word) || compact.contains(word));
    }).toList();
    final phrase = words.join(' ');
    int rank(SettingsItem item) {
      final titles = [fold(item.title), fold(item.englishTitle)];
      if (titles.any((title) => title.startsWith(phrase))) return 0;
      return titles.any((title) => title.contains(phrase)) ? 1 : 2;
    }

    final indexed = matches.indexed.toList()
      ..sort((lhs, rhs) {
        final order = rank(lhs.$2).compareTo(rank(rhs.$2));
        return order != 0 ? order : lhs.$1.compareTo(rhs.$1);
      });
    return [for (final entry in indexed) entry.$2];
  }

  /// Korean titles carry U+2060 word joiners for line breaking (`L10n.keepingWords`); search ignores them.
  static String fold(String text) => text.replaceAll('⁠', '').toLowerCase();
}

/// `SettingsHome`: Settings' top level for either mode. The Settings Assistant (Claude through the chat server) first
/// when [assistant] is given, a search field, the mode's own connection rows, then a short list of pages, those that
/// change the most first.
class SettingsHome extends StatefulWidget {
  const SettingsHome({
    super.key,
    required this.booru,
    this.video = false,
    required this.top,
    required this.open,
    this.leading = const [],
    this.bottom = const [],
    this.addonsCount,
    this.assistant,
  });
  final bool booru;

  /// What the Settings Assistant reads and changes. Without it (widget tests, as iOS UI tests that do not ask for it)
  /// Settings has no assistant and keeps a plain search field.
  final SettingsEnvironment? assistant;

  /// Video mode's Settings: its own pages and search list, apart from image mode's.
  final bool video;

  /// The website or server rows, first as an account is in the system Settings app.
  final List<Widget> top;

  /// First, above search, such as the community invitation.
  final List<Widget> leading;

  /// Last, under the pages, such as the developer section.
  final List<Widget> bottom;
  final void Function(SettingsCategory category) open;

  /// The add-ons turned on, beside the Add-ons page.
  final int? addonsCount;

  @override
  State<SettingsHome> createState() => _SettingsHomeState();
}

class _SettingsHomeState extends State<SettingsHome> {
  final _query = TextEditingController();
  final _assistant = SettingsAssistant.device();

  @override
  void initState() {
    super.initState();
    _query.addListener(() => setState(() {}));
    // A split Settings opens on its first page, Explore & Search (Appearance in video mode), until one is chosen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final split = SettingsSplit.listOf(context);
      if (split == null || split.page != null) return;
      _open(SettingsCategory.groupsFor(video: widget.video).first.first);
    });
  }

  /// Opens a page: pushed in a single stack; in a split one shown beside the list, its row marked. Search results and
  /// the Settings Assistant's Open buttons go through here too.
  void _open(SettingsCategory category) {
    final split = SettingsSplit.listOf(context);
    if (split == null) return widget.open(category);
    split.tapping(_splitID(category), () => widget.open(category));
  }

  static String _splitID(SettingsCategory category) => 'category.${category.name}';

  @override
  void dispose() {
    _query.dispose();
    _assistant.dispose();
    super.dispose();
  }

  List<String> get _suggestionKeys => widget.video
      ? const ['Show thumbnails in two big columns', 'Use the light theme']
      : widget.booru
      ? const ['Show thumbnails in two big columns', 'Always load original images', 'Use the light theme']
      : const ['Read right to left like manga', 'Scroll through works like a webtoon', 'Show thumbnails in two big columns'];

  /// Nothing is sent while Settings is just open: only a request asked in the card or from search goes to the server.
  void _ask(String text) {
    final env = widget.assistant, request = text.trim();
    if (env == null || request.isEmpty || _assistant.busy) return;
    unawaited(_assistant.ask(request, env: env, booru: widget.booru, video: widget.video));
  }

  Widget _assistantCard(BuildContext context, SettingsEnvironment env) {
    final chat = env.chatStore;
    return ListenableBuilder(
      listenable: Listenable.merge([_assistant, chat]),
      builder: (context, _) => SettingsAssistantCard(
        assistant: _assistant,
        suggestions: [for (final key in _suggestionKeys) L10n.text(key)],
        // Beside a page the list is a column of rows: the card keeps to its content.
        minHeight: SettingsSplit.listOf(context) == null ? MediaQuery.sizeOf(context).height * 0.7 : 0,
        credits: chat.credits,
        onDevice: _assistant.onDevice?.name,
        onDeviceStatus: GeminiNanoAssistant.status,
        onDeviceDownload: GeminiNanoAssistant.download,
        ask: _ask,
        undo: (turn) => _assistant.undo(turn, env: env, booru: widget.booru, video: widget.video),
        open: _open,
      ),
    );
  }

  /// `Ask the Settings Assistant: “query”`, above the search results.
  Widget _askRow(BuildContext context, String query) => ListenableBuilder(
    listenable: _assistant,
    builder: (context, _) {
      final tint = (_assistant.busy ? TegnalColors.tertiaryLabel : TegnalColors.tint).resolveFrom(context);
      return Semantics(
        button: true,
        enabled: !_assistant.busy,
        child: FormRow(
          key: const Key('settings.assistant.ask'),
          onTap: _assistant.busy
              ? null
              : () {
                  _ask(query);
                  _query.clear();
                },
          child: Row(
            children: [
              Icon(CupertinoIcons.sparkles, size: 20, color: tint),
              const SizedBox(width: 12),
              Expanded(
                child: Text(L10n.text('assistant.askQuery', [query]), style: TegnalType.style(17, color: tint)),
              ),
            ],
          ),
        ),
      );
    },
  );

  Widget _pageRow(SettingsCategory category) => SettingsTileRow(
    key: Key('settings.category.${category.name}'),
    title: category.title,
    tile: _tile(category),
    value: category == SettingsCategory.addons && (widget.addonsCount ?? 0) > 0 ? '${widget.addonsCount}' : null,
    splitID: _splitID(category),
    onTap: () => _open(category),
  );

  /// Whether the home scene is in use and can be returned to.
  bool get _homeShown => HomeStage.shared.enabled && HomeStage.shared.goHome != null;

  /// Back to the home scene, the same journey as the swipe from the bottom.
  Widget _homeRow() => SettingsTileRow(
    key: const Key('settings.home'),
    title: L10n.text('Back to the Start'),
    tile: SettingsIconTile(tint: SystemColors.green.resolveFrom(context), icon: CupertinoIcons.house_fill),
    chevron: false,
    onTap: () => HomeStage.shared.goHome?.call(),
  );

  Widget _tile(SettingsCategory category) => SettingsIconTile(tint: category.tint.resolveFrom(context), glyph: category.glyph);

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    final query = _query.text.trim();
    final found = query.isEmpty ? const <SettingsItem>[] : SettingsCatalog.search(query, SettingsCatalog.items(booru: widget.booru, video: widget.video));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The community invitation comes first, above everything else, while it is due.
        if (query.isEmpty) ...widget.leading,
        if (widget.assistant case final env?) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 28), child: _assistantCard(context, env)),
        // Search waits below the assistant.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: QuietSearchField(child: CupertinoSearchTextField(key: const Key('settings.search'), controller: _query, placeholder: L10n.text('Search Settings'))),
        ),
        if (query.isNotEmpty && widget.assistant != null) ...[
          FormSection(rowColor: row, children: [_askRow(context, query)]),
          const SizedBox(height: 28),
        ],
        if (query.isNotEmpty)
          FormSection(
            rowColor: row,
            children: [
              if (found.isEmpty)
                FormRow(
                  minHeight: 52,
                  child: Text(L10n.text('No Matching Settings'), style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                ),
              for (final item in found)
                SettingsTileRow(
                  key: Key('settings.result.${item.id}'),
                  title: item.title,
                  subtitle: item.category.title,
                  tile: _tile(item.category),
                  splitID: _splitID(item.category),
                  onTap: () => _open(item.category),
                ),
            ],
          )
        else ...[
          FormSection(rowColor: row, children: [...widget.top, if (!widget.video) _pageRow(SettingsCategory.addons), _pageRow(SettingsCategory.usage)]),
          for (final group in SettingsCategory.groupsFor(video: widget.video)) ...[
            const SizedBox(height: 28),
            FormSection(
              rowColor: row,
              children: [
                for (final category in group) ...[
                  _pageRow(category),
                  // A button for the way back the swipe takes, under the page that sets how the app starts. Only where
                  // the home scene is in use.
                  if (category == SettingsCategory.start && _homeShown) _homeRow(),
                ],
              ],
            ),
          ],
          if (widget.bottom.isNotEmpty) ...[const SizedBox(height: 28), ...widget.bottom],
        ],
      ],
    );
  }
}
