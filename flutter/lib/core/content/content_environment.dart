import '../addons/addon_store.dart';

import 'package:flutter/foundation.dart';

import '../support/preferences.dart';
import '../support/swift_json.dart';
import '../support/swift_url.dart';
import '../local_folders/local_folders.dart';
import 'cover_queue.dart';
import 'fixture_content_source.dart';
import 'gallery_content.dart';
import 'manga_content_source.dart';
import 'manga_urls.dart';
import 'site_account.dart';
import 'site_fallback_content.dart';
import '../support/app_platform.dart';

/// The comics connection and explore settings of `AppEnvironment`, with the same
/// preference keys, so the explore screens and settings read one model.
class ContentEnvironment extends ChangeNotifier {
  ContentEnvironment({required this.browserPreferences, ContentProviding? source})
    : source = source ?? MangaContentSource.shared,
      _isOnboardingCompleted = browserPreferences.boolean('onboarding_completed') ?? false,
      _useEmbeddedBrowser = browserPreferences.boolean('use_embedded_browser') ?? false,
      _allowsMangaLanguageExceptions = browserPreferences.boolean('manga.languageExceptions') ?? false,
      _groupsArtists = browserPreferences.boolean(groupsArtistsKey) ?? true,
      _groupsUnknownArtists = browserPreferences.boolean(groupsUnknownArtistsKey) ?? false,
      _chosenComicSites = _strings(browserPreferences.object('manga.exploreSites')),
      _defaultTags = browserPreferences.string('manga.defaultTags') ?? '',
      _defaultExcludedTags = browserPreferences.string('manga.defaultExcludedTags') ?? '',
      _mangaBrowseCategory = browserPreferences.string('manga.browseCategory') ?? '',
      _hiddenMangaGalleryIDs = _ids(browserPreferences.object('manga.hiddenGalleryIDs')),
      _showsMangaTitles = browserPreferences.boolean('manga.grid.showTitles') ?? true,
      _showsMangaArtists = browserPreferences.boolean('manga.grid.showArtists') ?? true,
      _mangaGridShowsCategories = browserPreferences.boolean('manga.grid.showCategories') ?? false,
      _mangaListShowsCategories = browserPreferences.boolean('manga.list.showCategories') ?? true,
      _mangaUsesLegacySingleColumn = browserPreferences.boolean('manga.grid.legacySingleColumn') ?? false,
      _mangaColumns = browserPreferences.integer('grid_columns').clamp(0, 5),
      _mangaFolderColumns = browserPreferences.integer('folder_columns').clamp(0, 5),
      _mangaPreviewColumns = browserPreferences.integer('manga.preview.columns').clamp(0, 10),
      _mangaPreviewRows = (browserPreferences.integerOrNull('manga.preview.rows') ?? 5).clamp(1, 10),
      _mangaRemovesGridPadding = browserPreferences.boolean('manga.grid.noPadding') ?? false,
      _siteAccountSignedIn = SiteAccount.isSignedInAt(MangaUrls.configuredHost),
      _isSiteVerified = (browserPreferences.boolean('site_verified') ?? false) && supportsComicsAddress(browserPreferences.string('manga.site_address') ?? ''),
      // Like Swift's initializer, restoring the address does not reset what was discovered for it.
      _mangaSiteAddress = browserPreferences.string('manga.site_address') ?? '';

  /// The offline run the native UI tests and screenshots use: fixture works and a connected `comics.example`.
  factory ContentEnvironment.fixture({Preferences? preferences, Set<FixtureOption> options = const {}}) {
    ContentPreferences.isIsolated = true;
    final environment = ContentEnvironment(
      browserPreferences: preferences ?? MemoryPreferences(),
      source: FixtureContentSource(options: options),
    );
    environment.verifySite('comics.example');
    return environment;
  }

  final Preferences browserPreferences;

  /// Where explore reads works from: the connected site, or the fixture.
  final ContentProviding source;

  static Set<int> _ids(Object? value) => value is List ? value.whereType<String>().map(int.tryParse).nonNulls.toSet() : {};

  T _store<T>(String key, T value) {
    browserPreferences.set(key, value);
    notifyListeners();
    return value;
  }

  String _mangaSiteAddress;
  String get mangaSiteAddress => _mangaSiteAddress;
  set mangaSiteAddress(String value) {
    final previous = _mangaSiteAddress;
    final isNewSite = value.isNotEmpty && !ComicSites.all.contains(value);
    // A site connected before the list existed joins it before another takes its place.
    ComicSites.add(previous);
    _mangaSiteAddress = value;
    ComicSites.switchSite(from: previous, to: value);
    browserPreferences.set('manga.site_address', value);
    if (ContentPreferences.isIsolated) MangaUrls.preferences.set('manga.site_address', value);
    ComicSites.add(value);
    // Another set of websites is asked about afresh before a fill reads in bulk.
    if (isNewSite) CoverFillGuard.forget();
    _siteAccountSignedIn = SiteAccount.isSignedInAt(MangaUrls.configuredHost);
    notifyListeners();
  }

  /// The connected comics websites, the active one included.
  List<String> get comicSites => ComicSites.all;

  /// Makes another connected site the active one.
  void switchComicsSite(String site) {
    if (site == _mangaSiteAddress || !ComicSites.all.contains(site)) return;
    isSiteVerified = true;
    mangaSiteAddress = site;
  }

  /// Website priority: lists that show several websites keep the copy of a shared work from the
  /// higher one, and saved works try them in this order after the checked website.
  void reorderComicSites(List<String> order) {
    ComicSites.reorder(order);
    notifyListeners();
  }

  /// Forgets a site; forgetting the active one moves to the next, or disconnects.
  void removeComicsSite(String site) {
    final remaining = ComicSites.all.where((value) => value != site).toList();
    if (site == _mangaSiteAddress) {
      if (remaining.isNotEmpty) {
        switchComicsSite(remaining.first);
      } else {
        isSiteVerified = false;
        mangaSiteAddress = '';
      }
    }
    ComicSites.remove(site);
    final folder = LocalFolders.folderForSite(site);
    if (folder != null) LocalFolders.remove(folder.id);
    // A removed website's account goes with it.
    SiteAccount.signOutAt(site);
    CoverFillGuard.forget();
    WorkSiteMemory.shared.forget(site);
    notifyListeners();
  }

  bool _isSiteVerified;
  bool get isSiteVerified => _isSiteVerified;
  set isSiteVerified(bool value) => _isSiteVerified = _store('site_verified', value);

  bool _isOnboardingCompleted;
  bool get isOnboardingCompleted => _isOnboardingCompleted;
  set isOnboardingCompleted(bool value) => _isOnboardingCompleted = _store('onboarding_completed', value);

  /// New opt-in fallback; the old preference selected native UI versus an external browser.
  bool _useEmbeddedBrowser;
  bool get useEmbeddedBrowser => _useEmbeddedBrowser && AppPlatform.hasWebView;
  set useEmbeddedBrowser(bool value) => _useEmbeddedBrowser = _store('use_embedded_browser', value);

  bool _allowsMangaLanguageExceptions;
  bool get allowsMangaLanguageExceptions => _allowsMangaLanguageExceptions;
  set allowsMangaLanguageExceptions(bool value) => _allowsMangaLanguageExceptions = _store('manga.languageExceptions', value);

  /// Settings › Explore & Search › Group Works by Artist: off, Explore is rows of cards only
  /// (`AuthorRuns.preferenceKey`).
  static const groupsArtistsKey = 'explore.groupsArtists';
  bool _groupsArtists;
  bool get groupsArtists => _groupsArtists;
  set groupsArtists(bool value) => _groupsArtists = _store(groupsArtistsKey, value);

  /// Settings › Explore & Search › Group Unknown Artists Together: off, works that name no artist
  /// stay cards (`AuthorRuns.unknownPreferenceKey`). Read only while [groupsArtists] is on.
  static const groupsUnknownArtistsKey = 'explore.groupsUnknownArtists';
  bool _groupsUnknownArtists;
  bool get groupsUnknownArtists => _groupsUnknownArtists;
  set groupsUnknownArtists(bool value) => _groupsUnknownArtists = _store(groupsUnknownArtistsKey, value);

  /// The comics websites Explore and its searches list together, picked as image mode picks
  /// its servers. Null until someone picks.
  List<String>? _chosenComicSites;
  static List<String>? _strings(Object? value) => value is List ? value.whereType<String>().toList() : null;

  /// The connected websites lists show. One picked website, or none picked yet, is the checked
  /// one, so switching websites elsewhere still changes what is listed; with several picked,
  /// the checked one is always among them. A single connected website is always listed.
  List<String> get listedComicSites => listedSites(comicSites, active: _mangaSiteAddress, chosen: _chosenComicSites);

  static List<String> listedSites(List<String> sites, {required String active, List<String>? chosen}) {
    if (sites.length <= 1) return sites.isEmpty && active.isNotEmpty ? [active] : sites;
    if (chosen == null || chosen.length == 1) return sites.where((site) => site == active).toList();
    if (chosen.isEmpty) return const [];
    return sites.where((site) => chosen.contains(site) || site == active).toList();
  }

  /// The websites picked after tapping [site] in the menu, and the one to check, if it changes.
  static ({List<String> chosen, String? check}) toggling(String site, {required List<String> listed, required List<String> sites, required String active}) {
    final next = listed.toList();
    if (!next.remove(site)) next.add(site);
    final chosen = sites.where(next.contains).toList();
    return (chosen: chosen, check: chosen.isEmpty || chosen.contains(active) ? null : chosen.first);
  }

  /// Whether lists mix several websites.
  bool get listsSeveralComicSites => listedComicSites.length > 1;

  /// Adds or removes a website from the listed ones. Removing the checked website checks
  /// another listed one, so reading and accounts follow what is shown.
  void toggleListedComicSite(String site) {
    final next = toggling(site, listed: listedComicSites, sites: comicSites, active: _mangaSiteAddress);
    _chosenComicSites = _store('manga.exploreSites', next.chosen);
    if (next.check != null) switchComicsSite(next.check!);
  }

  String _defaultTags;
  String get defaultTags => _defaultTags;
  set defaultTags(String value) => _defaultTags = _store('manga.defaultTags', value);

  String _defaultExcludedTags;
  String get defaultExcludedTags => _defaultExcludedTags;
  set defaultExcludedTags(String value) => _defaultExcludedTags = _store('manga.defaultExcludedTags', value);

  /// The tags every comics search adds: the person's own, then those of add-ons that are on.
  /// Add-on tags are never written into [defaultTags], so turning an add-on off takes them away again.
  String get searchDefaultTags => _joining(defaultTags, AddonRuntime.shared.effects.comicsInclude);
  String get searchExcludedTags => _joining(defaultExcludedTags, AddonRuntime.shared.effects.comicsExclude);
  static String _joining(String own, List<String> added) => added.isEmpty ? own : [own, ...added].where((term) => term.isNotEmpty).join(' ');

  /// The category the main comics feed is narrowed to, empty for all.
  String _mangaBrowseCategory;
  String get mangaBrowseCategory => _mangaBrowseCategory;
  set mangaBrowseCategory(String value) => _mangaBrowseCategory = _store('manga.browseCategory', value);

  Set<int> _hiddenMangaGalleryIDs;
  Set<int> get hiddenMangaGalleryIDs => _hiddenMangaGalleryIDs;
  set hiddenMangaGalleryIDs(Set<int> value) {
    _hiddenMangaGalleryIDs = {...value};
    _store('manga.hiddenGalleryIDs', (value.toList()..sort()).map((id) => '$id').toList());
  }

  /// Reads synced preferences again after a library sync wrote them. Only changed values
  /// are assigned: writing back absent defaults would upload them as fresh edits.
  void reloadSyncedPreferences() {
    final preferences = browserPreferences;
    final tags = preferences.string('manga.defaultTags') ?? '';
    final exclusions = preferences.string('manga.defaultExcludedTags') ?? '';
    final hidden = _ids(preferences.object('manga.hiddenGalleryIDs'));
    final address = preferences.string('manga.site_address') ?? '';
    final verified = (preferences.boolean('site_verified') ?? false) && supportsComicsAddress(address);
    final changed =
        _defaultTags != tags ||
        _defaultExcludedTags != exclusions ||
        !setEquals(_hiddenMangaGalleryIDs, hidden) ||
        _isSiteVerified != verified ||
        _mangaSiteAddress != address;
    _defaultTags = tags;
    _defaultExcludedTags = exclusions;
    _hiddenMangaGalleryIDs = hidden;
    _isSiteVerified = verified;
    if (_mangaSiteAddress != address) {
      final previous = _mangaSiteAddress;
      ComicSites.add(previous);
      _mangaSiteAddress = address;
      ComicSites.switchSite(from: previous, to: address);
      ComicSites.add(address);
    }
    if (changed) notifyListeners();
  }

  void setMangaGalleryHidden(int id, {required bool hidden}) {
    if (id <= 0) return;
    hiddenMangaGalleryIDs = hidden ? {..._hiddenMangaGalleryIDs, id} : (_hiddenMangaGalleryIDs.toSet()..remove(id));
  }

  void blockMangaArtist(String name) {
    final artist = excludedTagRule(name);
    if (artist.isEmpty || excludesMangaTag('artist:$artist')) return;
    toggleExcludedMangaTag('artist:$artist');
  }

  /// Whether every comics search leaves out works with this tag, such as `female:big breasts` or `artist:name`.
  bool excludesMangaTag(String tag) {
    final rule = excludedTagRule(tag);
    return rule.isNotEmpty && splitWhitespace(defaultExcludedTags).any((term) => _sameExclusion(term, rule));
  }

  /// Adds the tag to Default Excluded Tags, or takes it out again. Returns whether searches now leave it out.
  bool toggleExcludedMangaTag(String tag) {
    final rule = excludedTagRule(tag);
    if (rule.isEmpty) return false;
    final existing = splitWhitespace(defaultExcludedTags);
    if (existing.any((term) => _sameExclusion(term, rule))) {
      defaultExcludedTags = existing.where((term) => !_sameExclusion(term, rule)).join(' ');
      return false;
    }
    defaultExcludedTags = [...existing, rule].join(' ');
    return true;
  }

  /// A tag as Default Excluded Tags writes it: underscores inside, no minus sign.
  static String excludedTagRule(String tag) => splitWhitespace(tag).join('_');

  static bool _sameExclusion(String term, String rule) {
    final lower = term.toLowerCase(), target = rule.toLowerCase();
    return lower == target || lower == '-$target';
  }

  /// One chosen column in comics is the tag list: a small cover with the work's tags beside it.
  bool get mangaListsTags => _mangaColumns == 1 && !_mangaUsesLegacySingleColumn;

  /// One column as it was before the tag list: one large cover a row.
  bool _mangaUsesLegacySingleColumn;
  bool get mangaUsesLegacySingleColumn => _mangaUsesLegacySingleColumn;
  set mangaUsesLegacySingleColumn(bool value) => _mangaUsesLegacySingleColumn = _store('manga.grid.legacySingleColumn', value);

  /// The columns cover cards are laid out by; the tag list leaves them automatic.
  int get mangaThumbnailColumns => mangaListsTags ? 0 : _mangaColumns;

  bool _showsMangaTitles;
  bool get showsMangaTitles => _showsMangaTitles;
  set showsMangaTitles(bool value) => _showsMangaTitles = _store('manga.grid.showTitles', value);

  bool _showsMangaArtists;
  bool get showsMangaArtists => _showsMangaArtists;
  set showsMangaArtists(bool value) => _showsMangaArtists = _store('manga.grid.showArtists', value);

  /// Thumbnails and the tag list each keep their own choice: off on covers, on in rows.
  bool get showsMangaCategories => mangaListsTags ? _mangaListShowsCategories : _mangaGridShowsCategories;
  set showsMangaCategories(bool value) {
    if (mangaListsTags) {
      _mangaListShowsCategories = _store('manga.list.showCategories', value);
    } else {
      _mangaGridShowsCategories = _store('manga.grid.showCategories', value);
    }
  }

  bool _mangaGridShowsCategories;
  bool _mangaListShowsCategories;

  /// Both layouts' category choices back to their defaults.
  void resetMangaCategories() {
    _mangaGridShowsCategories = _store('manga.grid.showCategories', false);
    _mangaListShowsCategories = true;
    browserPreferences.remove('manga.list.showCategories');
    notifyListeners();
  }

  /// Zero follows the screen width.
  int _mangaColumns;
  int get mangaColumns => _mangaColumns;
  set mangaColumns(int value) => _mangaColumns = _store('grid_columns', value.clamp(0, 5));

  int _mangaFolderColumns;
  int get mangaFolderColumns => _mangaFolderColumns;
  set mangaFolderColumns(int value) => _mangaFolderColumns = _store('folder_columns', value.clamp(0, 5));

  /// Zero follows twice the resolved artwork grid column count.
  int _mangaPreviewColumns;
  int get mangaPreviewColumns => _mangaPreviewColumns;
  set mangaPreviewColumns(int value) => _mangaPreviewColumns = _store('manga.preview.columns', value.clamp(0, 10));

  int _mangaPreviewRows;
  int get mangaPreviewRows => _mangaPreviewRows;
  set mangaPreviewRows(int value) => _mangaPreviewRows = _store('manga.preview.rows', value.clamp(1, 10));

  bool _mangaRemovesGridPadding;
  bool get mangaRemovesGridPadding => _mangaRemovesGridPadding;
  set mangaRemovesGridPadding(bool value) => _mangaRemovesGridPadding = _store('manga.grid.noPadding', value);

  /// Signed in to the connected website, for sites that use accounts.
  bool _siteAccountSignedIn;
  bool get siteAccountSignedIn => _siteAccountSignedIn;
  void refreshSiteAccount() {
    _siteAccountSignedIn = SiteAccount.isSignedInAt(MangaUrls.configuredHost);
    notifyListeners();
  }

  /// The first feed of the comics tab as Explore opens it: the reader's language and Japanese, Popular, or the
  /// reader's last choice there when Claude AI Translation is off.
  GalleryQuery get launchMangaQuery {
    final opening = ExploreOpening.current();
    final query = GalleryQuery(language: opening.language, sort: opening.sort)
        .filteredTo(mangaBrowseCategory)
        .applyingDefaults(tags: searchDefaultTags, excluded: searchExcludedTags)
        .copyWith(allowsLanguageExceptions: allowsMangaLanguageExceptions);
    return query.copyWith(sort: query.sort.resolvedFor(query.language));
  }

  static bool supportsComicsAddress(String input) {
    final value = input.trim();
    if (value.isEmpty) return false;
    final url = SwiftURLComponents.parse(value.contains('://') ? value : 'https://$value');
    final host = url?.host?.toLowerCase();
    if (url == null || host == null || host.isEmpty) return false;
    if (url.user != null || url.password != null) return false;
    if (!host.contains('.') && host != 'localhost') return false;
    if (host.startsWith('.') || host.endsWith('.')) return false;
    if (!ContentPreferences.isIsolated && ['example', 'test', 'invalid'].contains(host.split('.').last)) return false;
    final scheme = url.scheme.toLowerCase();
    return scheme == 'https' || scheme == 'http';
  }

  static String normalizedComicsAddress(String input) {
    final raw = input.trim();
    final host = SwiftURLComponents.parse(raw.contains('://') ? raw : 'https://$raw')?.host?.toLowerCase();
    if (host == null) return raw.toLowerCase();
    // As for image servers, a site is the same with or without `www.`, and its other hosts
    // are named from the bare one.
    return host.startsWith('www.') ? host.substring(4) : host;
  }

  /// Connects a picked folder as a comics site and checks it, so Explore shows its works at once.
  /// A folder alone is enough to use comics mode without any website.
  Future<LocalFolder> connectComicsFolder({required String location, required String name}) async {
    final folder = await LocalFolders.add(location: location, name: name, kind: LocalFolderKind.comics);
    ComicSites.add(folder.siteKey);
    isSiteVerified = true;
    if (_mangaSiteAddress != folder.siteKey) mangaSiteAddress = folder.siteKey;
    _chosenComicSites = null;
    browserPreferences.remove('manga.exploreSites');
    notifyListeners();
    return folder;
  }

  bool verifySite(String input) {
    final cleaned = input.trim();
    final isValid = supportsComicsAddress(cleaned);
    if (isValid) {
      isSiteVerified = true;
      mangaSiteAddress = normalizedComicsAddress(cleaned);
    }
    return isValid;
  }
}
