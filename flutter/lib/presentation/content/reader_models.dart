import 'dart:math' as math;
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/foundation.dart' show ValueNotifier;

import '../../core/booru/booru_models.dart';
import '../../core/content/gallery_content.dart';
import '../../core/content/manga_urls.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../../core/taste/taste_models.dart';
import 'image_translation.dart';

/// The reader's two preference stores: comics options live in the standard
/// defaults, image-mode options in their own store (`ReaderPreferences`).
abstract final class ReaderPreferences {
  /// Comics reader options and reading progress (`ReaderPreferences.defaults`).
  static Preferences get defaults => ContentPreferences.defaults;

  static const doubleTapZoomKey = 'reader.doubleTapZoom';

  /// Comics pages zoom on a double tap unless a person turned it off.
  static bool get doubleTapZooms => defaults.boolean(doubleTapZoomKey) ?? true;

  static const continuousTranslationKey = 'reader.continuousTranslation';

  /// On by default where the device has the on-device AI model: translation stays on while pages
  /// turn, a quick translation shows first and the model's reading of the page replaces it. Without
  /// the model it cannot be on, and Translate shows the standard translation of one page.
  static bool get continuousTranslation => (defaults.boolean(continuousTranslationKey) ?? true) && AITranslationModel.usable;

  /// Turned on before, on a device that turns out not to have the model.
  static bool get wantsUnavailableAI => defaults.boolean(continuousTranslationKey) == true && AITranslationModel.checked && !AITranslationModel.usable;

  /// On by default: a work with a version in the preferred language shows a banner in the viewer.
  static const versionBannerKey = 'reader.versionBanner';

  /// Image-mode viewer options, installed at launch from `AppPreferences.booruDefaults`.
  static Preferences booruDefaults = MemoryPreferences();

  static void install(AppPreferences preferences) => booruDefaults = preferences.booruDefaults;
}

/// Preference keys and native defaults of the viewer settings.
abstract final class ReaderSettingKeys {
  static const resumeBehavior = 'reader.resumeBehavior';
  static const imageQuality = BooruImageQuality.viewerKey; // automatic, image mode
  static const thumbnailQuality = BooruImageQuality.thumbnailKey; // automatic, image mode (Appearance)
  static const showNotes = 'booru.showNotes'; // true, image mode
  static const pagesPerSpread = 'reader.pagesPerSpread'; // 1
  static const coverAlone = 'reader.coverAlone'; // true; two-page spreads show the cover by itself
  static const autoAdvance = 'reader.autoAdvance'; // false
  static const autoSeconds = 'reader.autoSeconds'; // 10.0, 2...120
  static const mode = 'reader.mode'; // horizontal
  static const rtl = 'reader.rtl'; // false
  static const bottomMenu = 'reader.bottomMenu'; // false
  static const pageNumber = 'reader.pageNumber'; // false
  static const keepAwake = 'reader.keepAwake'; // true
  static const prefetch = 'reader.prefetch'; // 3; 0, 2, 3 or 5
  static const dimming = 'reader.dimming'; // 0.0, 0...0.65
  static const tapNavigation = 'reader.tapNavigation'; // true
  static const doubleTapZoom = 'reader.doubleTapZoom'; // true
  static const continuousBackSwipe = 'reader.continuousBackSwipe'; // false
  static const continuousWorkSwipe = 'reader.continuousWorkSwipe'; // false
  static const continuousPreviewSwipe = 'reader.continuousPreviewSwipe'; // false
  static const helpHidden = 'reader.helpHidden'; // false
  static const translationLanguage = 'reader.translationLanguage';
}

/// The viewer settings with their native defaults, read from one store.
class ReaderSettings {
  ReaderSettings(this.defaults);
  final Preferences defaults;

  double _number(String key, double fallback) {
    final value = defaults.object(key);
    return value is num ? value.toDouble() : fallback;
  }

  ReaderResumeBehavior get resumeBehavior => ReaderResumeBehavior.stored(defaults);
  int get pagesPerSpread => defaults.integerOrNull(ReaderSettingKeys.pagesPerSpread) ?? 1;
  bool get coverAlone => defaults.boolean(ReaderSettingKeys.coverAlone) ?? true;
  bool get autoAdvance => defaults.boolean(ReaderSettingKeys.autoAdvance) ?? false;
  double get autoSeconds => _number(ReaderSettingKeys.autoSeconds, 10);
  ReaderMode get mode => ReaderMode.fromRawValue(defaults.string(ReaderSettingKeys.mode)) ?? ReaderMode.horizontal;
  bool get rtl => defaults.boolean(ReaderSettingKeys.rtl) ?? false;
  bool get bottomMenu => defaults.boolean(ReaderSettingKeys.bottomMenu) ?? false;
  bool get pageNumber => defaults.boolean(ReaderSettingKeys.pageNumber) ?? false;
  bool get keepAwake => defaults.boolean(ReaderSettingKeys.keepAwake) ?? true;
  int get prefetch => defaults.integerOrNull(ReaderSettingKeys.prefetch) ?? 3;
  double get dimming => _number(ReaderSettingKeys.dimming, 0);
  bool get tapNavigation => defaults.boolean(ReaderSettingKeys.tapNavigation) ?? true;
  bool get continuousBackSwipe => defaults.boolean(ReaderSettingKeys.continuousBackSwipe) ?? false;
  bool get continuousWorkSwipe => defaults.boolean(ReaderSettingKeys.continuousWorkSwipe) ?? false;
  bool get continuousPreviewSwipe => defaults.boolean(ReaderSettingKeys.continuousPreviewSwipe) ?? false;
  bool get helpHidden => defaults.boolean(ReaderSettingKeys.helpHidden) ?? false;
  BooruImageQuality get imageQuality => BooruImageQuality.stored(defaults, ReaderSettingKeys.imageQuality);
  bool get showNotes => defaults.boolean(ReaderSettingKeys.showNotes) ?? true;
}

/// Swipe Up for Work Information in Continuous Scroll is off by default. Earlier builds could
/// leave it on, so it is switched off once; turning it back on afterwards sticks.
abstract final class ReaderPreferenceDefaults {
  static void apply(Preferences defaults) {
    if (defaults.boolean('reader.informationSwipeDefaultOff') == true) return;
    defaults.remove(ReaderSettingKeys.continuousPreviewSwipe);
    defaults.set('reader.informationSwipeDefaultOff', true);
  }
}

/// "Reset Viewer Settings": removes the viewer options only, never progress or connections.
abstract final class ReaderPreferenceReset {
  static const keys = [
    'reader.resumeBehavior', 'reader.pagesPerSpread', 'reader.coverAlone', 'reader.autoAdvance', 'reader.autoSeconds', 'reader.mode', 'reader.rtl', //
    'reader.bottomMenu', 'reader.pageNumber', 'reader.keepAwake', 'reader.prefetch', 'reader.dimming', 'reader.tapNavigation', //
    'reader.doubleTapZoom',
    'reader.continuousTranslation',
    'reader.continuousPreviewSwipe',
    'reader.continuousWorkSwipe',
    'reader.continuousBackSwipe',
    'reader.helpHidden', //
    'reader.translationLanguage',
    'reader.translationBackground',
    'reader.translationOpacity',
    'reader.translationKeepsEffects',
    'reader.versionBanner',
  ];

  static void reset({required bool booru, Preferences? defaults}) {
    final store = defaults ?? (booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults);
    for (final key in [
      ...keys,
      if (booru) ...[BooruImageQuality.viewerKey, BooruImageQuality.legacyOriginalKey, BooruImageQuality.legacyReducedDataKey, 'booru.showNotes'],
    ]) {
      store.remove(key);
    }
    ViewerGesture.reset(booru: booru, defaults: store);
  }
}

/// The last page read in each work, one-based, under `reader_page_<id>`.
abstract final class ReaderProgress {
  static String key(int galleryID) => 'reader_page_$galleryID';
  static int saved(int galleryID, {Preferences? defaults}) => (defaults ?? ReaderPreferences.defaults).integer(key(galleryID));
  static void save(int galleryID, int page, {Preferences? defaults}) => (defaults ?? ReaderPreferences.defaults).set(key(galleryID), page);
}

enum ReaderMode {
  horizontal,
  vertical,
  continuous;

  String get rawValue => name;
  static ReaderMode? fromRawValue(String? value) => values.where((mode) => mode.name == value).firstOrNull;

  String get title => switch (this) {
    horizontal => L10n.text('Horizontal Paging'),
    vertical => L10n.text('Vertical Paging'),
    continuous => L10n.text('Continuous Scroll'),
  };
}

/// What tapping a comics thumbnail opens: the viewer, or work information first.
enum MangaThumbnailOpening {
  viewer,
  information;

  static const preferenceKey = 'manga.showInformationBeforeReading';

  static MangaThumbnailOpening stored([Preferences? defaults]) =>
      ((defaults ?? ReaderPreferences.defaults).boolean(preferenceKey) ?? false) ? information : viewer;

  ContentRoute route(int id, DiscoveryContext context) => this == information ? DiscoveredGalleryRoute(id, context) : DiscoveredReaderRoute(id, 1, context);

  String url(int id) => this == information ? MangaUrls.galleryUrl(id) : MangaUrls.readerUrl(id);
}

/// What a thumbnail does for each gesture, chosen in Settings for each mode. A comic opens on a
/// tap, joins Up Next on a double tap and is bookmarked on a hold; an image opens on a tap, does
/// nothing on a double tap and is added to favorites on a hold, unless changed.
enum ThumbnailAction {
  open,
  details,
  bookmark,
  upNext,
  favorite,
  folder,
  none;

  String get title => switch (this) {
    open => L10n.text('Open'),
    details => L10n.text('Work Details'),
    bookmark => L10n.text('Bookmark'),
    upNext => L10n.text('Add to Up Next'),
    favorite => L10n.text('Favorite'),
    folder => L10n.text('Save to Folder'),
    none => L10n.text('No Action'),
  };
}

enum ThumbnailGesture {
  tap,
  doubleTap,
  hold;

  String get title => switch (this) {
    tap => L10n.text('Tap'),
    doubleTap => L10n.text('Double Tap'),
    hold => L10n.text('Touch and Hold'),
  };

  /// Comics keep theirs with the reader's options; image mode keeps its own.
  String key({bool booru = false}) => '${booru ? 'booru' : 'manga'}.gesture.$name';
  static Preferences store({bool booru = false}) => booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults;

  /// Ticks when a gesture's action changes, so thumbnails on screen pick it up.
  static final changes = ValueNotifier<int>(0);

  ThumbnailAction standard({bool booru = false}) => switch (this) {
    tap => ThumbnailAction.open,
    doubleTap => booru ? ThumbnailAction.none : ThumbnailAction.upNext,
    hold => booru ? ThumbnailAction.favorite : ThumbnailAction.bookmark,
  };

  /// A tap must always do something, or a work could not be opened at all.
  List<ThumbnailAction> choices({bool booru = false}) {
    final all = booru
        ? const [ThumbnailAction.open, ThumbnailAction.favorite, ThumbnailAction.folder, ThumbnailAction.none]
        : const [ThumbnailAction.open, ThumbnailAction.details, ThumbnailAction.bookmark, ThumbnailAction.upNext, ThumbnailAction.none];
    return this == tap ? all.where((action) => action != ThumbnailAction.none).toList() : all;
  }

  ThumbnailAction action({bool booru = false, Preferences? defaults}) {
    final stored = (defaults ?? store(booru: booru)).string(key(booru: booru));
    return choices(booru: booru).where((action) => action.name == stored).firstOrNull ?? standard(booru: booru);
  }

  void choose(ThumbnailAction action, {bool booru = false, Preferences? defaults}) {
    (defaults ?? store(booru: booru)).set(key(booru: booru), action.name);
    changes.value++;
  }
}

/// What a gesture inside the viewer does, chosen in the viewer settings for each mode. The
/// viewer keeps taps, swipes, pinches and the pull to close for itself; these three are free.
enum ViewerAction {
  zoom,
  bookmark,
  favorite,
  folder,
  download,
  share,
  details,
  previews,
  menu,
  translate,
  none;

  String get title => switch (this) {
    zoom => L10n.text('Zoom In or Out'),
    bookmark => L10n.text('Bookmark'),
    favorite => L10n.text('Favorite'),
    folder => L10n.text('Save to Folder'),
    download => L10n.text('Download Work'),
    share => L10n.text('Share'),
    details => L10n.text('Work Details'),
    previews => L10n.text('Preview'),
    menu => L10n.text('Quick Menu'),
    translate => L10n.text('Translate'),
    none => L10n.text('No Action'),
  };

  /// Offered to TalkBack as a custom action of the page: zoom and the quick menu already are.
  bool get isCustomAction => this != zoom && this != menu && this != none;
}

enum ViewerGesture {
  hold,
  doubleTap,
  twoFingerTap;

  String get title => switch (this) {
    hold => L10n.text('Touch and Hold'),
    doubleTap => L10n.text('Double Tap'),
    twoFingerTap => L10n.text('Two-Finger Tap'),
  };

  /// The same key in each mode's store, beside the viewer's other options.
  String get key => 'reader.gesture.$name';
  static Preferences store({bool booru = false}) => booru ? ReaderPreferences.booruDefaults : ReaderPreferences.defaults;

  /// Ticks when a gesture's action changes, so pages on screen pick it up.
  static final changes = ValueNotifier<int>(0);

  /// Today's behaviour: a hold saves the work or image, a double tap zooms, two fingers do nothing.
  ViewerAction standard({bool booru = false}) => switch (this) {
    hold => booru ? ViewerAction.favorite : ViewerAction.bookmark,
    doubleTap => ViewerAction.zoom,
    twoFingerTap => ViewerAction.none,
  };

  List<ViewerAction> choices({bool booru = false}) {
    final shared = booru
        ? const [
            ViewerAction.favorite,
            ViewerAction.folder,
            ViewerAction.download,
            ViewerAction.share,
            ViewerAction.details,
            ViewerAction.menu,
            ViewerAction.translate,
            ViewerAction.none,
          ]
        : const [
            ViewerAction.bookmark,
            ViewerAction.download,
            ViewerAction.share,
            ViewerAction.details,
            ViewerAction.previews,
            ViewerAction.menu,
            ViewerAction.translate,
            ViewerAction.none,
          ];
    return this == doubleTap ? [ViewerAction.zoom, ...shared] : shared;
  }

  /// A double tap follows the older Double Tap to Zoom switch: off, it does nothing, and taps
  /// stop waiting for a second one.
  ViewerAction action({bool booru = false, Preferences? defaults}) {
    final preferences = defaults ?? store(booru: booru);
    if (this == doubleTap && preferences.boolean(ReaderPreferences.doubleTapZoomKey) == false) return ViewerAction.none;
    final stored = preferences.string(key);
    return choices(booru: booru).where((action) => action.name == stored).firstOrNull ?? standard(booru: booru);
  }

  void choose(ViewerAction action, {bool booru = false, Preferences? defaults}) {
    final preferences = defaults ?? store(booru: booru);
    preferences.set(key, action.name);
    // Older versions and the viewer's tap timing read the switch.
    if (this == doubleTap) preferences.set(ReaderPreferences.doubleTapZoomKey, action != ViewerAction.none);
    changes.value++;
  }

  static void reset({bool booru = false, Preferences? defaults}) {
    final preferences = defaults ?? store(booru: booru);
    for (final gesture in values) {
      preferences.remove(gesture.key);
    }
    changes.value++;
  }

  /// The page's TalkBack actions for what the gestures do, once each.
  static List<(ViewerGesture, ViewerAction)> customActions({bool booru = false, Preferences? defaults}) {
    final seen = <ViewerAction>{};
    return [
      for (final gesture in values)
        if (gesture.action(booru: booru, defaults: defaults) case final action when action.isCustomAction && seen.add(action)) (gesture, action),
    ];
  }
}

enum ReaderResumeBehavior {
  ask,
  continueReading,
  fromBeginning;

  String get rawValue => name;

  String get title => switch (this) {
    ask => L10n.text('Ask Before Continuing'),
    continueReading => L10n.text('Continue Reading'),
    fromBeginning => L10n.text('Start from Beginning'),
  };

  static ReaderResumeBehavior stored(Preferences defaults) =>
      values.where((behavior) => behavior.name == defaults.string(ReaderSettingKeys.resumeBehavior)).firstOrNull ?? ask;

  ReaderOpening opening({required int initial, required int saved, required bool resumesProgress}) {
    // Only the first page read is nothing to continue from, so it opens without asking.
    if (!resumesProgress || initial > 1 || saved <= 1) return ReaderOpening.page(math.max(1, initial));
    return switch (this) {
      ask => ReaderOpening.confirmation(saved),
      continueReading => ReaderOpening.page(saved),
      fromBeginning => const ReaderOpening.page(1),
    };
  }
}

/// Where a reader opens, possibly after asking whether to continue.
class ReaderOpening {
  const ReaderOpening.page(this.page) : needsConfirmation = false;
  const ReaderOpening.confirmation(this.page) : needsConfirmation = true;

  final int page;
  final bool needsConfirmation;

  int get initialPage => needsConfirmation ? 1 : page;
  ReaderOpening resolved({required bool continuing}) => ReaderOpening.page(continuing ? page : 1);

  @override
  bool operator ==(Object other) => other is ReaderOpening && other.page == page && other.needsConfirmation == needsConfirmation;
  @override
  int get hashCode => Object.hash(page, needsConfirmation);
  @override
  String toString() => needsConfirmation ? 'confirmation($page)' : 'page($page)';
}

/// How tall each page is for its width in Continuous Scroll (`ReaderPageShape`). A page's own image
/// wins once it has shown; before that the site's size; and a page the site gave no size (some sites
/// list sizes only for the first preview page) takes the shape of the nearest page that has one, not a square.
abstract final class ReaderPageShape {
  /// A4 portrait, for a work where no page has a known shape yet.
  static const fallback = 1.414;

  static double? ratio(Size size) => size.width > 0 && size.height > 0 ? size.height / size.width : null;

  static List<double> ratios(List<GalleryPage> pages, {Map<int, double> measured = const {}}) {
    final known = [for (final (index, page) in pages.indexed) measured[index] ?? ratio(Size(page.width.toDouble(), page.height.toDouble()))];
    final result = List<double>.filled(pages.length, fallback);
    double? previous;
    for (var index = 0; index < pages.length; index++) {
      previous = known[index] ?? previous;
      if (previous != null) result[index] = previous;
    }
    // Pages before the first known one take its shape.
    final first = known.indexWhere((value) => value != null);
    if (first > 0) result.fillRange(0, first, known[first]!);
    return result;
  }
}

/// Spread arithmetic: zero-based page indices grouped by 1–4 pages per view.
abstract final class ReaderLayout {
  static const pagesKey = 'reader.pagesPerSpread';

  /// Pages per View's Automatic choice, the default.
  static const automatic = 0;

  /// How many pages a spread shows. Automatic shows two side by side when the viewer is wider than
  /// tall, as on a tablet or a foldable turned on its side: a portrait page is as tall as the
  /// screen either way, so the second page fills space that would otherwise be black. Continuous
  /// Scroll fits pages to the width, so it keeps one per row for long strips.
  static int resolved(int preference, {required Size size, required String mode}) {
    if (preference != automatic) return count(preference);
    return mode != ReaderMode.continuous.rawValue && size.width > size.height ? 2 : 1;
  }

  static int count(int value) => math.min(4, math.max(1, value));
  static const coverKey = ReaderSettingKeys.coverAlone;

  /// Two-page spreads keep the cover by itself, then pair 2–3, 4–5…, as a printed book opens, so facing
  /// pages drawn as one picture meet in the middle. Only for two pages a view in the paged modes.
  static bool coverAlone(bool preference, {required int count, required String mode}) =>
      preference && ReaderLayout.count(count) == 2 && mode != ReaderMode.continuous.rawValue;

  /// Pages wider than tall, by the sizes the website gave: a picture drawn across two facing pages, scanned
  /// as one. A spread shows one by itself, as a printed book shows it across both pages. Only the website's
  /// sizes count, never a loaded image's, so spreads stay put while pages load (a page without a size is upright).
  static Set<int> widePages(List<GalleryPage> pages) => {
    for (var index = 0; index < pages.length; index++)
      if (pages[index].height > 0 && pages[index].width > pages[index].height * wideRatio) index,
  };

  /// How much wider than tall a page must be to show alone: a little, so a square page still pairs.
  static const wideRatio = 1.15;

  /// How many pages the spread starting at [start] would show with no end to the work.
  static int _span(int start, {required int count, required bool coverAlone, required Set<int> wide}) {
    if (coverAlone && start == 0) return 1;
    if (wide.contains(start)) return 1;
    var length = 1;
    while (length < ReaderLayout.count(count) && !wide.contains(start + length)) {
      length++;
    }
    return length;
  }

  /// Whether spreads follow the fixed pattern, with no wide page to break it.
  static bool _regular(int count, Set<int> wide) => wide.isEmpty || ReaderLayout.count(count) == 1;

  /// Every spread's start up to and including the one holding [page].
  static List<int> _starts(int page, {required int count, required bool coverAlone, required Set<int> wide}) {
    final result = <int>[];
    var spread = 0;
    while (spread <= page) {
      result.add(spread);
      spread += _span(spread, count: count, coverAlone: coverAlone, wide: wide);
    }
    return result;
  }

  /// Where the spread holding [page] starts.
  static int start(int page, {required int count, bool coverAlone = false, Set<int> wide = const {}}) {
    final value = math.max(0, page);
    if (!_regular(count, wide)) return _starts(value, count: count, coverAlone: coverAlone, wide: wide).last;
    if (coverAlone) return value == 0 ? 0 : (value - 1) ~/ 2 * 2 + 1;
    return value ~/ ReaderLayout.count(count) * ReaderLayout.count(count);
  }

  /// How many pages the spread starting at [start] shows: the cover or a wide page alone, the last spread what is left.
  static int length(int start, {required int count, required int total, bool coverAlone = false, Set<int> wide = const {}}) {
    final full = _regular(count, wide)
        ? (coverAlone && start == 0 ? 1 : ReaderLayout.count(count))
        : _span(math.max(0, start), count: count, coverAlone: coverAlone, wide: wide);
    return math.max(1, math.min(full, total - start));
  }

  /// The start of the spread [delta] spreads from the one starting at [start], not kept inside the work.
  static int step(int start, {required int delta, required int count, bool coverAlone = false, Set<int> wide = const {}}) {
    if (!_regular(count, wide)) {
      if (delta >= 0) {
        var spread = start;
        for (var index = 0; index < delta; index++) {
          spread += _span(spread, count: count, coverAlone: coverAlone, wide: wide);
        }
        return spread;
      }
      final all = _starts(math.max(0, start), count: count, coverAlone: coverAlone, wide: wide);
      final at = all.lastIndexWhere((value) => value <= start) + delta;
      return at >= 0 ? all[at] : at;
    }
    if (!coverAlone) return start + delta * ReaderLayout.count(count);
    var spread = start;
    for (var index = 0; index < delta.abs(); index++) {
      spread = delta > 0 ? (spread == 0 ? 1 : spread + 2) : (spread <= 1 ? spread - 1 : spread - 2);
    }
    return spread;
  }

  static int next(int page, {required int delta, required int count, required int total, bool coverAlone = false, Set<int> wide = const {}}) {
    final moved = step(
      start(page, count: count, coverAlone: coverAlone, wide: wide),
      delta: delta,
      count: count,
      coverAlone: coverAlone,
      wide: wide,
    );
    return math.min(math.max(0, moved), start(math.max(0, total - 1), count: count, coverAlone: coverAlone, wide: wide));
  }

  static int initialPage(int initial, {required int saved, required int total, required int count, bool coverAlone = false, Set<int> wide = const {}}) {
    final preferred = initial > 1 ? initial : math.max(initial, saved);
    final page = math.min(math.max(1, preferred) - 1, math.max(0, total - 1));
    return start(page, count: count, coverAlone: coverAlone, wide: wide);
  }

  /// The position of the spread starting at (or holding) [page] among all spreads, for a pager.
  static int spreadIndex(int page, {required int count, bool coverAlone = false, Set<int> wide = const {}}) {
    if (!_regular(count, wide)) return _starts(math.max(0, page), count: count, coverAlone: coverAlone, wide: wide).length - 1;
    final first = start(page, count: count, coverAlone: coverAlone);
    if (!coverAlone) return first ~/ ReaderLayout.count(count);
    return first == 0 ? 0 : (first + 1) ~/ 2;
  }

  /// The page the spread at [index] among all spreads starts on.
  static int startOfSpread(int index, {required int count, bool coverAlone = false, Set<int> wide = const {}}) {
    if (!_regular(count, wide)) return step(0, delta: math.max(0, index), count: count, coverAlone: coverAlone, wide: wide);
    return coverAlone ? (index == 0 ? 0 : index * 2 - 1) : index * ReaderLayout.count(count);
  }

  /// How many spreads a work of [total] pages has.
  static int spreads(int total, {required int count, bool coverAlone = false, Set<int> wide = const {}}) {
    if (total <= 0) return 0;
    return spreadIndex(total - 1, count: count, coverAlone: coverAlone, wide: wide) + 1;
  }
}

/// Which way a long page scrolls: a tall strip down, a panorama sideways.
enum ReaderLongPageAxis { vertical, horizontal }

/// A page far taller or far wider than the place it is shown in, in the paged modes and the image
/// viewer (iOS `ReaderLongPage`): a long webtoon strip, a panorama. Fitted whole it would be a thin
/// sliver, so it is shown at a readable size, the screen cropping it to a pleasant shape, and the
/// reader scrolls through it before the page turns. Ordinary pages and two-page spreads stay fitted
/// (they never reach [elongation]). Continuous Scroll does not use this.
abstract final class ReaderLongPage {
  /// How much more elongated than its place a page must be.
  static const excess = 1.4;

  /// How elongated a page must be in itself: twice as tall as wide, or twice as wide as tall. An
  /// ordinary page (about 1.4 tall for 1 wide) and a two-page spread (about 1.4 wide for 1 tall) never are.
  static const elongation = 2.0;

  /// The widest the part shown of a tall page gets, for its height: no wider than square.
  static const widestTallCrop = 1.0;

  /// The tallest the part shown of a wide page gets, for its width: about a page's shape.
  static const tallestWideCrop = 1.5;

  /// How far a tap or auto-advance moves through a long page, in screens: a little stays in view.
  static const stepFraction = 0.85;

  /// Which way a page of [image]'s shape scrolls in a place of [viewport]'s, or null when it is shown fitted.
  static ReaderLongPageAxis? axis(Size image, Size viewport) {
    if (image.width <= 0 || image.height <= 0 || viewport.width <= 0 || viewport.height <= 0) return null;
    final page = image.height / image.width, place = viewport.height / viewport.width;
    if (page >= elongation && page >= place * excess) return ReaderLongPageAxis.vertical;
    if (1 / page >= elongation && place >= page * excess) return ReaderLongPageAxis.horizontal;
    return null;
  }

  /// The page's size at zoom 1: fitted, or for a long page filling the place across (within the crop limits).
  static Size size(Size image, Size viewport, ReaderLongPageAxis? axis) {
    if (image.width <= 0 || image.height <= 0 || viewport.width <= 0 || viewport.height <= 0) return Size.zero;
    final scale = switch (axis) {
      ReaderLongPageAxis.vertical => math.min(viewport.width, viewport.height * widestTallCrop) / image.width,
      ReaderLongPageAxis.horizontal => math.min(viewport.height, viewport.width * tallestWideCrop) / image.height,
      null => math.min(viewport.width / image.width, viewport.height / image.height),
    };
    return Size(image.width * scale, image.height * scale);
  }

  /// Whether a drag moves within the page. One across it, or past the end it has reached, is left to the
  /// pager (the page turns) or to the swipes that close the viewer. [movement] is the finger's; [offset]
  /// is how far into the page the screen is, from 0 to [extent].
  static bool pansWithin(ReaderLongPageAxis axis, Offset movement, double offset, double extent) {
    final along = axis == ReaderLongPageAxis.vertical ? movement.dy : movement.dx;
    final across = axis == ReaderLongPageAxis.vertical ? movement.dx : movement.dy;
    if (along == 0 && across == 0) return true;
    if (along.abs() <= across.abs()) return false;
    // A finger moving down (or right) shows what is above (or left of) the screen: the offset falls.
    return along > 0 ? offset > 0.5 : offset < extent - 0.5;
  }

  /// The offset one step on (1) or back (-1) in reading order, or null at the end, when the page turns.
  /// A wide page read right to left runs from its right end.
  static double? step(int delta, ReaderLongPageAxis axis, {required bool rtl, required double offset, required double extent, required double length}) {
    final forward = axis == ReaderLongPageAxis.horizontal && rtl ? -1 : 1;
    final target = (offset + forward * delta.sign * length * stepFraction).clamp(0.0, math.max(0.0, extent)).toDouble();
    return (target - offset).abs() < 1 ? null : target;
  }

  /// Where a long page opens: at its start in reading order, or at its end when reached going back.
  static double start(ReaderLongPageAxis axis, {required bool rtl, required bool atEnd, required double extent}) =>
      (axis == ReaderLongPageAxis.horizontal && rtl) != atEnd ? math.max(0, extent) : 0;
}

enum ReaderGuideStep {
  navigation,
  tools,
  exit;

  int get rawValue => index;
  static ReaderGuideStep? fromRawValue(int value) => value >= 0 && value < values.length ? values[value] : null;

  String get title => switch (this) {
    navigation => L10n.text('Tap the Center'),
    tools => L10n.text('Your Quick Menu'),
    exit => L10n.text('Pull Down to Close'),
  };
}

/// The three-step coach mark over the real reader.
class ReaderGuideSession {
  ReaderGuideStep? _step;
  bool _hasStarted = false;

  ReaderGuideStep? get step => _step;
  bool get hasStarted => _hasStarted;

  void start() {
    _hasStarted = true;
    _step = ReaderGuideStep.navigation;
  }

  void openedMenu() {
    if (_step == ReaderGuideStep.navigation) _step = ReaderGuideStep.tools;
  }

  void advance() {
    final current = _step;
    if (current == null) return;
    _step = ReaderGuideStep.fromRawValue(current.rawValue + 1);
  }

  void finish() => _step = null;
}

/// The guide's wording follows the reader's mode and gesture settings.
class ReaderGuideConfiguration {
  factory ReaderGuideConfiguration({required bool booru, required Preferences defaults}) {
    final mode = ReaderMode.fromRawValue(defaults.string(ReaderSettingKeys.mode)) ?? ReaderMode.horizontal;
    return ReaderGuideConfiguration._(
      booru: booru,
      continuous: !booru && mode == ReaderMode.continuous,
      vertical: !booru && mode != ReaderMode.horizontal,
      rtl: defaults.boolean(ReaderSettingKeys.rtl) ?? false,
      tapNavigation: defaults.boolean(ReaderSettingKeys.tapNavigation) ?? true,
      informationSwipe:
          booru || ReaderInformationReveal.isEnabled(mode: mode.rawValue, continuousOptIn: defaults.boolean(ReaderSettingKeys.continuousPreviewSwipe) ?? false),
    );
  }

  const ReaderGuideConfiguration._({
    required this.booru,
    required this.continuous,
    required this.vertical,
    required this.rtl,
    required this.tapNavigation,
    required this.informationSwipe,
  });

  final bool booru;
  final bool continuous;
  final bool vertical;
  final bool rtl;
  final bool tapNavigation;
  final bool informationSwipe;

  String instruction(ReaderGuideStep step) => switch (step) {
    ReaderGuideStep.navigation => L10n.text(
      continuous
          ? 'Scroll to read. Tap the center to open your menu.'
          : tapNavigation
          ? 'Tap the sides to turn pages. Tap the center to open your menu.'
          : 'Swipe to turn pages. Tap the center to open your menu.',
    ),
    ReaderGuideStep.tools => L10n.text('Open work information, save or translate here. Change how you read in Viewer Detail Settings.'),
    ReaderGuideStep.exit => L10n.text(
      continuous
          ? 'Pull down from the top reading area to return to the list. Move back up to cancel.'
          : 'Pull the work down to return to the list. Move back up to cancel. Zoom out first.',
    ),
  };

  /// The highlighted area of a step in a full-screen overlay (`ReaderGuideOverlay.highlight`).
  /// The tools step highlights the quick menu's own bounds, expanded by 4 points.
  Rect highlight(ReaderGuideStep step, {required double width, required double height, required double safeTop, Rect? menuBounds}) {
    if (step == ReaderGuideStep.tools && menuBounds != null) return menuBounds.inflate(4);
    if (step == ReaderGuideStep.exit) return Rect.fromLTWH(12, safeTop, width - 24, 64);
    return Rect.fromLTWH(width * 0.3, height * 0.29, width * 0.4, height * 0.27);
  }

  @override
  bool operator ==(Object other) =>
      other is ReaderGuideConfiguration &&
      other.booru == booru &&
      other.continuous == continuous &&
      other.vertical == vertical &&
      other.rtl == rtl &&
      other.tapNavigation == tapNavigation &&
      other.informationSwipe == informationSwipe;
  @override
  int get hashCode => Object.hash(booru, continuous, vertical, rtl, tapNavigation, informationSwipe);
}

/// The sheets a comics reader presents (`ReaderSheet`).
enum ReaderSheet { settings, information, downloads }

/// Works the reader can page through: the list it was opened from.
class MangaReaderSequence {
  MangaReaderSequence([List<int>? ids]) : ids = ids ?? [];
  List<int> ids;

  /// Called on close with the work opened first and the one last viewed, so the
  /// list can scroll to the latter.
  void Function(int opened, int viewed)? prepareReturn;

  static int? neighbor(int id, {required int delta, required List<int> ids}) {
    final index = ids.indexOf(id);
    if (index < 0 || index + delta < 0 || index + delta >= ids.length) return null;
    return ids[index + delta];
  }
}

/// After closing the reader, the list scrolls to the last work viewed, if it changed and is still shown.
abstract final class MangaViewerReturn {
  static int? targetID({required int? openedID, required int viewedID, required Iterable<int> availableIDs}) {
    if (openedID == null || openedID == viewedID || !availableIDs.contains(viewedID)) return null;
    return viewedID;
  }
}

/// Swiping up from the bottom quarter opens work information.
abstract final class ReaderInformationReveal {
  static bool isEnabled({required String mode, required bool continuousOptIn}) => mode != ReaderMode.continuous.rawValue || continuousOptIn;

  static bool isInZone(Offset point, Rect bounds) => bounds.contains(point) && point.dy >= bounds.top + bounds.height * 0.75;

  static bool shouldReveal({required Offset delta, required Offset velocity}) =>
      ReaderDismissal.shouldExit(delta: Offset(delta.dx, -delta.dy), velocity: Offset(velocity.dx, -velocity.dy));
}

/// A pull that turns back by 8 points or more is cancelled, whatever its distance.
class ReaderExitIntent {
  double peak = 0;
  bool reversed = false;

  void update(double distance) {
    peak = math.max(peak, distance);
    if (peak - distance >= 8) reversed = true;
  }

  bool shouldFinish({required Offset delta, required Offset velocity}) =>
      !reversed && velocity.dy >= 0 && ReaderDismissal.shouldExit(delta: delta, velocity: velocity);
}

/// Pull-down-to-close thresholds.
abstract final class ReaderDismissal {
  /// Continuous scroll closes only from the 64 points below the safe area's top.
  static bool isInExitZone(Offset point, Rect bounds, {required double safeTop}) =>
      bounds.contains(point) && point.dy >= bounds.top + safeTop && point.dy <= bounds.top + safeTop + 64;

  static bool shouldExit({required Offset delta, required Offset velocity}) =>
      delta.dy > delta.dx.abs() * 1.25 && (delta.dy >= 96 || (delta.dy >= 24 && velocity.dy >= 550));

  /// The drag haptic threshold.
  static const threshold = 96.0;
}

/// While dragging to close, the page follows the finger and rounds its corners.
abstract final class ReaderExitMotion {
  static double offset(double distance) => math.max(0, distance);
  static double cornerRadius(double distance) => math.min(24, math.max(0, distance) / 4);
  static const cancelDuration = Duration(milliseconds: 220);
  static const finishDuration = Duration(milliseconds: 180);

  /// A drag starts only when it moves down more than sideways.
  static bool shouldBegin(Offset velocity) => velocity.dy > 0 && velocity.dy > velocity.dx.abs() * 1.25;

  /// The information swipe starts only when it moves up more than sideways.
  static bool shouldBeginReveal(Offset velocity) => -velocity.dy > velocity.dx.abs() * 1.25;
}

/// Horizontal swipes between works, and the back swipe from the leading edge.
abstract final class ReaderHorizontalSwipe {
  /// Within 44 points of the leading edge of the safe area.
  static bool isLeadingStart(Offset point, Rect bounds, {required double safeLeft, double safeTop = 0, double safeRight = 0, double safeBottom = 0}) {
    final safe = Rect.fromLTRB(bounds.left + safeLeft, bounds.top + safeTop, bounds.right - safeRight, bounds.bottom - safeBottom);
    return safe.contains(point) && point.dx <= safe.left + 44;
  }

  /// +1 for the next work (swipe left), -1 for the previous; null when not a clear horizontal swipe.
  static int? direction({required Offset delta, required bool backOnly}) {
    if ((backOnly && delta.dx <= 0) || delta.dx.abs() <= 80 || delta.dx.abs() <= delta.dy.abs() * 1.5) return null;
    return delta.dx < 0 ? 1 : -1;
  }

  /// A work swipe starts only when it moves sideways at least 1.5 times as much as vertically.
  static bool shouldBegin(Offset velocity, {required bool backOnly}) => (!backOnly || velocity.dx > 0) && velocity.dx.abs() > velocity.dy.abs() * 1.5;
}

/// Where a tap on a page leads: the center third toggles the menu, the sides turn pages.
abstract final class ReaderTap {
  /// `x` is the tap position as a fraction of the page width. Returns the page delta, 0 for the menu, null for nothing.
  static int? action(double x, {required bool tapNavigation, required bool rtl}) {
    if (x >= 0.3 && x <= 0.7) return 0;
    if (!tapNavigation) return null;
    return (x < 0.3 ? -1 : 1) * (rtl ? -1 : 1);
  }
}

/// Hardware keyboard commands shared by the readers.
enum ReaderShortcut {
  exit('Escape'),
  previous('ArrowLeft'),
  next('ArrowRight'),
  menu('m'),
  favorite('f'),
  details('i');

  const ReaderShortcut(this.rawValue);
  final String rawValue;

  static ReaderShortcut? fromRawValue(String value) => values.where((shortcut) => shortcut.rawValue == value).firstOrNull;

  String get title => switch (this) {
    exit => 'Exit',
    previous => 'Previous',
    next => 'Next',
    menu => 'Quick Menu',
    favorite => 'Toggle Saved',
    details => 'Work Details',
  };

  String get displayKey => switch (this) {
    exit => 'Esc',
    previous => '←',
    next => '→',
    _ => rawValue.toUpperCase(),
  };
}
