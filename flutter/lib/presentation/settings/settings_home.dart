import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;

import '../../core/support/app_platform.dart';
import '../../core/support/l10n.dart';
import '../../core/support/network_bypass.dart' show BypassMode;
import '../design/grouped_form.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../home/home_stage.dart';
import 'settings_rows.dart';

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
  const SettingsTileRow({super.key, required this.title, required this.tile, this.subtitle, this.value, this.onTap, this.chevron = true});
  final String title;
  final String? subtitle;
  final String? value;
  final Widget tile;
  final VoidCallback? onTap;
  final bool chevron;

  @override
  double get separatorInset => settingsIconInset;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: FormRow(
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
                ? Text(title, style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)))
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
                      const SizedBox(height: 2),
                      Text(subtitle!, style: TegnalType.style(12, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                    ],
                  ),
          ),
          if (value != null) ...[
            Text(
              value!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context)),
            ),
            const SizedBox(width: 6),
          ],
          if (chevron) Icon(CupertinoIcons.chevron_right, size: 15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
        ],
      ),
    ),
  );
}

/// `SettingsItem`: one setting or page search finds, as in iOS's `SettingsCatalog`.
class SettingsItem {
  const SettingsItem(this.id, this.titleKey, this.category, {this.detailKey, this.keywords = ''});
  final String id;
  final String titleKey;
  final SettingsCategory category;

  /// What tells apart settings that share a title, such as each mode's Strong Network Security.
  final String? detailKey;

  /// Extra English words search matches, such as "dark" for the theme.
  final String keywords;

  String get title => [L10n.text(titleKey), if (detailKey != null) L10n.text(detailKey!)].join(' · ');

  /// The English title, which search also matches in every language.
  String get englishTitle => [titleKey, ?detailKey].join(' · ');
}

/// `SettingsCatalog`: every setting search knows about, for one mode, and the search itself.
abstract final class SettingsCatalog {
  static List<SettingsItem> items({required bool booru, bool video = false}) {
    if (video) return videoItems();
    const b = SettingsCategory.browsing, v = SettingsCategory.viewer, a = SettingsCategory.appearance, l = SettingsCategory.language;
    const lib = SettingsCategory.library;
    return [
      // Explore & Search
      if (AppPlatform.hasWebView) const SettingsItem('browse.embeddedBrowser', 'Use Embedded Browser', b),
      if (!booru) const SettingsItem('browse.informationFirst', 'Show Work Information Before Reading', b),
      const SettingsItem('browse.groupsArtists', 'Group Works by Artist', b, keywords: 'artist run row strip group together feed'),
      const SettingsItem('browse.groupsUnknownArtists', 'Group Unknown Artists Together', b, keywords: 'unknown artist no artist anonymous run row group together'),
      const SettingsItem('browse.thumbnailGestures', 'Thumbnail Gestures', b),
      if (booru) const SettingsItem('browse.blacklist', 'Tag Blacklist', b, keywords: 'block hide tag filter'),
      if (!booru) ...const [
        SettingsItem('search.languageExceptions', 'Allow Language Filter Exceptions', b),
        SettingsItem('search.requireTags', 'Default Tags', b, keywords: 'filter include'),
        SettingsItem('search.hideTags', 'Default Excluded Tags', b, keywords: 'block hide blacklist filter artist'),
      ],
      const SettingsItem('search.rememberHistory', 'Remember Search History', b),
      const SettingsItem('search.keepHistory', 'Keep History', b),
      SettingsItem('browse.recent', booru ? 'Recently Opened Images' : 'Recently Opened Works', b, keywords: 'recent history'),
      const SettingsItem('browse.recentInSaved', 'Show as Folder in Saved', b),
      // Viewer
      if (!booru) ...const [
        SettingsItem('reader.resume', 'When Reopening a Work', v),
        SettingsItem('reader.mode', 'Reading Mode', v, keywords: 'scroll webtoon vertical'),
        SettingsItem('reader.pages', 'Pages per View', v, keywords: 'spread two pages'),
      ],
      const SettingsItem('reader.rtl', 'Read Right to Left', v, keywords: 'manga direction rtl'),
      const SettingsItem('reader.tapNavigation', 'Tap the Sides to Turn Pages', v),
      const SettingsItem('reader.doubleTapZoom', 'Double Tap to Zoom', v),
      const SettingsItem('reader.gestures', 'Gestures in the Viewer', v, keywords: 'hold long press two fingers double tap'),
      if (booru) ...const [
        SettingsItem('reader.notes', 'Show Notes on Images', v),
        SettingsItem('reader.imageQuality', 'Image Quality', v, keywords: 'original full size resolution sample data cellular reduce smaller'),
      ],
      const SettingsItem('reader.bottomMenu', 'Show Quick Menu at Bottom', v),
      const SettingsItem('reader.pageNumber', 'Show Page Number', v),
      if (!booru) const SettingsItem('reader.versionBanner', 'Preferred Language Version Banner', v),
      const SettingsItem('reader.keepAwake', 'Keep Screen Awake While Reading', v, keywords: 'sleep lock'),
      const SettingsItem('reader.dimming', 'Dim Screen', v, keywords: 'brightness dark night'),
      const SettingsItem('reader.autoAdvance', 'Auto Advance', v, keywords: 'slideshow automatic'),
      if (!booru) const SettingsItem('reader.prefetch', 'Prefetch Pages', v, keywords: 'preload data'),
      const SettingsItem('reader.guide', 'Reader Guide', v, keywords: 'help gestures tutorial'),
      // Appearance & Layout
      const SettingsItem('appearance.theme', 'Appearance', a, keywords: 'theme dark light mode color'),
      const SettingsItem('appearance.thumbnailSize', 'Grid Columns', a, keywords: 'size thumbnail bigger smaller'),
      const SettingsItem('appearance.folderSize', 'Folder Columns', a),
      const SettingsItem('appearance.noSpacing', 'Show Without Spacing', a, keywords: 'padding gap margin'),
      if (booru) const SettingsItem('appearance.fitThumbnails', 'Fit Entire Thumbnails', a, keywords: 'crop'),
      if (booru) const SettingsItem('appearance.thumbnailQuality', 'Thumbnail Quality', a, keywords: 'grid preview resolution sharp blurry data'),
      if (!booru) ...const [
        SettingsItem('appearance.previewColumns', 'Preview Columns', a),
        SettingsItem('appearance.previewRows', 'Preview Rows per Page', a),
        SettingsItem('appearance.titles', 'Show Work Titles', a),
        SettingsItem('appearance.artists', 'Show Work Artists', a),
        SettingsItem('appearance.categories', 'Show Work Categories', a),
        SettingsItem('appearance.legacySingleColumn', 'Use Legacy 1 Column', a, keywords: 'single column tags list'),
      ],
      // Language & Translation
      const SettingsItem('language.app', 'App Language', l),
      if (!booru) ...const [
        SettingsItem('language.preferred', 'Preferred Language', l),
        SettingsItem('language.artistWorks', 'Artist Works Language', l),
        SettingsItem('language.tagWorks', 'Tag Works Language', l),
      ],
      // The viewers' translation, on this page since it left the viewer's settings.
      const SettingsItem('translation.cloud', 'Claude AI Translation', l, keywords: 'translate ai claude anthropic server privacy cloud'),
      if (AppPlatform.hasImageTranslation && !booru) const SettingsItem('translation.method', 'Translation Method', l, keywords: 'translate ai'),
      if (AppPlatform.hasImageTranslation) const SettingsItem('language.translation', 'Translation Language', l, keywords: 'translate'),
      const SettingsItem('translation.ai', 'AI Translation', l, keywords: 'translate pages api key deepl chatgpt gemini'),
      const SettingsItem('translation.comicText', 'Comic Text Recognition', l, keywords: 'translate ocr japanese model'),
      if (AppPlatform.hasImageTranslation) ...const [
        SettingsItem('translation.effects', 'Leave Sound Effects Untranslated', l, keywords: 'translate effect onomatopoeia'),
        SettingsItem('translation.background', 'Text Background', l, keywords: 'translate color background'),
      ],
      if (!booru && AppPlatform.hasImageTranslation)
        const SettingsItem('language.feedTitles', 'Translate Titles in Lists', l, keywords: 'translate title feed list'),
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

  /// Video mode's own list: its playback page, its appearance and language, and the pages for the
  /// whole app. Nothing of image mode's is in it.
  static List<SettingsItem> videoItems() {
    const p = SettingsCategory.playback, a = SettingsCategory.appearance, l = SettingsCategory.language;
    return [
      // Video Playback
      const SettingsItem('playback.muted', 'Start Without Sound', p, keywords: 'mute sound audio'),
      const SettingsItem('playback.quality', 'Picture Quality', p, keywords: 'resolution data'),
      const SettingsItem('playback.skip', 'Double-Tap Skips', p, keywords: 'seek forward back'),
      const SettingsItem('playback.next', 'Play the Next Video', p, keywords: 'autoplay continue'),
      const SettingsItem('playback.pip', 'Picture in Picture', p, keywords: 'pip floating window'),
      const SettingsItem('playback.previews', 'Preview Clips', p, keywords: 'preview autoplay data'),
      const SettingsItem('playback.recent', 'Show Recent Videos in Saved', p, keywords: 'recent history'),
      const SettingsItem('playback.gestures', 'Thumbnail Gestures', p, keywords: 'double tap hold'),
      const SettingsItem('playback.downloadQuality', 'video.download.quality', p, keywords: 'download offline'),
      const SettingsItem('playback.downloadWiFi', 'video.download.wifi', p, keywords: 'download wifi cellular'),
      // Appearance & Layout
      const SettingsItem('appearance.theme', 'Appearance', a, keywords: 'theme dark light mode color'),
      const SettingsItem('appearance.thumbnailSize', 'Grid Columns', a, keywords: 'size thumbnail bigger smaller'),
      const SettingsItem('appearance.folderSize', 'Folder Columns', a),
      const SettingsItem('appearance.noSpacing', 'Show Without Spacing', a, keywords: 'padding gap margin'),
      // Language & Translation
      const SettingsItem('language.app', 'App Language', l),
      if (AppPlatform.hasImageTranslation) ...const [
        SettingsItem('language.translation', 'Translation Language', l, keywords: 'translate'),
        SettingsItem('language.feedTitles', 'Translate Titles in Lists', l, keywords: 'translate title feed list'),
      ],
      ..._appItems(),
    ];
  }

  /// The pages every mode shares, since they belong to the whole app.
  static List<SettingsItem> _appItems() {
    const s = SettingsCategory.start, p = SettingsCategory.privacy, n = SettingsCategory.network, h = SettingsCategory.help;
    return [
      // Start & Safe Mode
      const SettingsItem('start.safeMode', 'Safe Mode', s, keywords: 'safe kids sfw'),
      // One Censor covers every mode, so every mode's search finds it.
      const SettingsItem('start.censor', 'Censor', s, keywords: 'mosaic blur censor nsfw hide cover'),
      const SettingsItem('start.learning', 'Open in Learning Mode', s),
      const SettingsItem('start.viewing', 'Open in Viewing Mode', s),
      // Privacy & Security
      const SettingsItem('privacy.incognito', 'Incognito Mode', p, keywords: 'private history'),
      const SettingsItem('privacy.capture', 'Hide During Screen Recording', p, keywords: 'screenshot mirror'),
      for (final mode in BypassMode.values)
        SettingsItem('network.bypass.${mode.name}', 'Strong Network Security', n, detailKey: mode.titleKey, keywords: 'network block bypass filtering sni vpn https unicorn ${mode.name}'),
      const SettingsItem('network.dns', 'Encrypted DNS', n, keywords: 'network dns'),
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
  /// with the query first, then one holding it whole, then the rest in page order.
  static List<SettingsItem> search(String query, List<SettingsItem> items) {
    final words = fold(query).split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList();
    if (words.isEmpty) return const [];
    final matches = items.where((item) {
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
  static String fold(String text) => text.replaceAll('\u2060', '').toLowerCase();
}

/// `SettingsHome`: Settings' top level for either mode. A search field, the mode's own
/// connection rows, then a short list of pages, those that change the most first.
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
  });
  final bool booru;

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

  @override
  void initState() {
    super.initState();
    _query.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Widget _pageRow(SettingsCategory category) => SettingsTileRow(
    key: Key('settings.category.${category.name}'),
    title: category.title,
    tile: _tile(category),
    value: category == SettingsCategory.addons && (widget.addonsCount ?? 0) > 0 ? '${widget.addonsCount}' : null,
    onTap: () => widget.open(category),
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
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: CupertinoSearchTextField(key: const Key('settings.search'), controller: _query, placeholder: L10n.text('Search Settings')),
        ),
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
                  onTap: () => widget.open(item.category),
                ),
            ],
          )
        else ...[
          FormSection(
            rowColor: row,
            children: [...widget.top, if (!widget.video) _pageRow(SettingsCategory.addons), _pageRow(SettingsCategory.usage)],
          ),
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
