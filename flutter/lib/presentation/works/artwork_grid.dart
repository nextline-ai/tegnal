import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart' show RenderProxySliver, RenderSliverMultiBoxAdaptor, SliverMultiBoxAdaptorParentData;

import '../../core/content/gallery_content.dart';
import '../../core/support/l10n.dart';
import '../design/tegnal_theme.dart';
import '../content/feed_title_translation.dart';
import 'comics_tag_row.dart';

/// `ArtworkCellStyle`: everything scales with the cell against a 160 pt reference.
class ArtworkCellStyle {
  const ArtworkCellStyle({
    this.width = 160,
    this.removesPadding = false,
    this.showsTitle = true,
    this.showsArtists = true,
    this.showsCategory = false,
    this.columns = 1,
    this.spacing = 14,
    this.listsTags = false,
    this.savedTags = const {},
  });

  final double width;
  final bool removesPadding;
  final bool showsTitle;
  final bool showsArtists;
  final bool showsCategory;
  final int columns;

  /// The gap between cards in the grid.
  final double spacing;

  /// A comics list drawn as rows: a small cover with the work's tags beside it.
  final bool listsTags;

  /// Saved tags (`ComicsTagRow.key`), which a row puts first.
  final Set<String> savedTags;

  /// A card in a sideways strip, which stays a cover card when the list shows rows.
  double get stripWidth => listsTags ? ComicsTagRow.stripWidth : width;

  ArtworkCellStyle copyWith({double? width, bool? showsArtists, bool? listsTags}) => ArtworkCellStyle(
    width: width ?? this.width,
    removesPadding: removesPadding,
    showsTitle: showsTitle,
    showsArtists: showsArtists ?? this.showsArtists,
    showsCategory: showsCategory,
    columns: columns,
    spacing: spacing,
    listsTags: listsTags ?? this.listsTags,
    savedTags: savedTags,
  );

  double get scale => math.min(1, math.max(0.2, width / 160));
  double inset(double value) => removesPadding ? 0 : value * scale;
  double radius(double value) => inset(value);
  double fontSize(double value, {double minimum = 8}) => math.max(minimum, value * scale);
}

/// `ArtworkGridGeometry`: column count, cell width, gaps and margins solved together.
class ArtworkGridGeometry {
  factory ArtworkGridGeometry({required double width, required int columns, double minimum = 160, required bool removesPadding, int maximumColumns = 5}) {
    final available = math.max(1.0, width);
    final count = columns == 0
        ? math.max(1, ((available - (removesPadding ? 0 : 32) + 14) / (minimum + 14)).floor())
        : math.min(math.max(1, maximumColumns), math.max(1, columns));
    final gaps = (count - 1).toDouble();
    final proposed = (available - 32 - gaps * 14) / count;
    final cellWidth = removesPadding
        ? available / count
        : proposed >= 160
        ? proposed
        : available / (count + (32 + gaps * 14) / 160);
    final scale = math.min(1.0, cellWidth / 160);
    return ArtworkGridGeometry._(count, cellWidth, removesPadding ? 0 : 14 * scale, removesPadding ? 0 : 16 * scale);
  }

  const ArtworkGridGeometry._(this.count, this.cellWidth, this.spacing, this.margin);

  /// The tag list's rows: one on a phone, side by side where each keeps room for its tags.
  static ArtworkGridGeometry rows({required double width, required bool accessibility}) {
    const margin = 16.0, spacing = 10.0;
    final count = accessibility ? 1 : math.max(1, ((width - margin * 2 + spacing) / (ComicsTagRow.minimumWidth + spacing)).floor());
    final cell = (width - margin * 2 - spacing * (count - 1)) / count;
    return ArtworkGridGeometry._(count, math.max(1, cell), spacing, margin);
  }

  final int count;
  final double cellWidth;
  final double spacing;
  final double margin;

  /// `artworkMinimum(width:)`: the narrowest an artwork card may be before Automatic drops a
  /// column. Phones and foldables held either way keep 160 pt; wider windows let cards grow a
  /// little with the screen, so a tablet shows three columns upright and four on its side rather
  /// than rows of phone-sized cards.
  static double artworkMinimum(double width) => math.min(300, 160 + math.max(0, width - 600) * 0.2);

  /// The narrowest a folder tile in Saved may be before Automatic drops a column: wider once the
  /// window is wider than a phone, whose folders are fine at that size.
  static double folderMinimum(double width) => width > wideWidth ? 240 : 160;

  /// Saved's grid in every mode: its folder tiles and whatever else the tab shows take this size.
  /// [regular] is a window wider than a phone (an iPad's regular width).
  static ArtworkGridGeometry folders({required double width, required int chosen, bool? regular, required bool accessibility, required bool removesPadding}) {
    final minimum = (regular ?? width > wideWidth) ? 240.0 : 160.0;
    final columns = accessibility ? 1 : columnsFor(chosen: chosen, width: width, minimum: minimum);
    return ArtworkGridGeometry(width: width, columns: columns, minimum: minimum, removesPadding: removesPadding, maximumColumns: 12);
  }

  /// A folder tile is square, as tall as it is wide, its name inside the square.
  Size get folderTile => Size(cellWidth, cellWidth);

  /// Large text sizes show one tile or card a row.
  static bool accessibilityText(double textScale) => textScale >= 1.35;

  /// Wider than any phone, or a foldable on its side.
  static const wideWidth = 602.0;

  /// A chosen column count describes a phone held upright, where Automatic shows two. A wider
  /// window keeps that choice relative to its own Automatic count: four chosen shows twice as many
  /// columns as Automatic there, two the same number, so cards grow with the screen too.
  static int columnsFor({required int chosen, required double width, double? minimum, int phoneAutomatic = 2}) {
    if (chosen <= 0 || width <= wideWidth) return chosen;
    final automatic = ArtworkGridGeometry(width: width, columns: 0, minimum: minimum ?? artworkMinimum(width), removesPadding: false).count;
    return math.min(12, math.max(1, (chosen * automatic / phoneAutomatic).round()));
  }

  /// A video's picture is wide where a cover is tall, so one fills a phone's width and takes about
  /// the height of a row of covers; wider windows fit more side by side.
  static const videoMinimum = 300.0;
}

/// Grid preferences that live in Settings; the defaults match a fresh native install.
class ArtworkGridPreferences {
  const ArtworkGridPreferences({
    this.columns = 0,
    this.removesPadding = false,
    this.showsTitles = true,
    this.showsArtists = true,
    this.showsCategories = false,
    this.listsTags = false,
    this.savedTags = const {},
  });

  /// Comics work grids only: rows with tags instead of cover cards. Folder tiles ignore it.
  final bool listsTags;
  final Set<String> savedTags;
  final int columns;
  final bool removesPadding;
  final bool showsTitles;
  final bool showsArtists;
  final bool showsCategories;

  ArtworkGridPreferences tagList(bool lists, Set<String> saved) => ArtworkGridPreferences(
    columns: columns,
    removesPadding: removesPadding,
    showsTitles: showsTitles,
    showsArtists: showsArtists,
    showsCategories: showsCategories,
    listsTags: lists,
    savedTags: saved,
  );
}

/// Online, saved, recommended and downloaded artwork share the same density.
/// Returns sliver content so it can sit inside a feed's scroll view.
class ArtworkGridSliver extends StatelessWidget {
  const ArtworkGridSliver({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.preferences = const ArtworkGridPreferences(),
    this.topMarginScale = 1,
    this.folders = false,
    this.wide = false,
  }) : lineCount = null,
       lineBuilder = null,
       findLine = null,
       leading = null,
       anchor = null;

  /// `ArtworkGrid(rows: true)`: the content lays out its own lines, each the grid's width,
  /// instead of one card per cell. [lineCount] says how many lines the grid's columns make.
  const ArtworkGridSliver.lines({
    super.key,
    required int Function(ArtworkCellStyle style) this.lineCount,
    required Widget Function(BuildContext context, int line, ArtworkCellStyle style) this.lineBuilder,
    this.preferences = const ArtworkGridPreferences(),
    this.topMarginScale = 1,
    this.findLine,
    this.leading,
    this.anchor,
    this.wide = false,
  }) : itemCount = 0,
       itemBuilder = _noItem,
       folders = false;

  static Widget _noItem(BuildContext context, int index, ArtworkCellStyle style) => const SizedBox.shrink();

  int? _find(Key key, ArtworkCellStyle style) {
    final offset = leading == null ? 0 : 1;
    if (key == _leadingKey) return offset == 1 ? 0 : null;
    final line = findLine!(key, style);
    return line == null ? null : line + offset;
  }

  final int itemCount;
  final Widget Function(BuildContext context, int index, ArtworkCellStyle style) itemBuilder;
  final int Function(ArtworkCellStyle style)? lineCount;
  final Widget Function(BuildContext context, int line, ArtworkCellStyle style)? lineBuilder;

  /// Where the line with this key now is, so a line on screen stays where it is when lines
  /// before it go away; lines are found by their place in the list otherwise.
  final int? Function(Key key, ArtworkCellStyle style)? findLine;

  /// Shown above the first line as a line of its own, inset as the controls above the grid are,
  /// so it coming or going leaves the lines on screen where they are.
  final Widget? leading;

  /// Keeps the lines on screen where they are while lines before them go away.
  final LinesInPlace? anchor;
  static const _leadingKey = ValueKey('artworkGrid.leading');
  final ArtworkGridPreferences preferences;
  final double topMarginScale;

  /// Folder cards, which keep their own larger minimum on wide screens.
  final bool folders;

  /// Video cards: one wide card across a phone, more on wider windows (`ArtworkGridGeometry.videoMinimum`).
  final bool wide;

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final accessibility = ArtworkGridGeometry.accessibilityText(MediaQuery.textScalerOf(context).scale(1));
        final width = constraints.crossAxisExtent;
        final ArtworkGridGeometry geometry;
        if (folders) {
          geometry = ArtworkGridGeometry.folders(
            width: width,
            chosen: preferences.columns,
            accessibility: accessibility,
            removesPadding: preferences.removesPadding,
          );
        } else if (preferences.listsTags && !wide) {
          geometry = ArtworkGridGeometry.rows(width: width, accessibility: accessibility);
        } else {
          final minimum = wide ? ArtworkGridGeometry.videoMinimum : ArtworkGridGeometry.artworkMinimum(width);
          geometry = ArtworkGridGeometry(
            width: width,
            columns: accessibility
                ? 1
                : ArtworkGridGeometry.columnsFor(chosen: preferences.columns, width: width, minimum: minimum, phoneAutomatic: wide ? 1 : 2),
            minimum: minimum,
            removesPadding: preferences.removesPadding,
            maximumColumns: 12,
          );
        }
        final style = ArtworkCellStyle(
          width: geometry.cellWidth,
          removesPadding: preferences.removesPadding,
          showsTitle: preferences.showsTitles,
          showsArtists: preferences.showsArtists,
          showsCategory: preferences.showsCategories,
          columns: geometry.count,
          spacing: geometry.spacing,
          listsTags: preferences.listsTags && !folders && !wide,
          savedTags: preferences.savedTags,
        );
        final lines = lineCount;
        final rows = lines != null ? lines(style) : (itemCount / geometry.count).ceil();
        final grid = SliverPadding(
          padding: EdgeInsets.fromLTRB(geometry.margin, geometry.margin * topMarginScale, geometry.margin, geometry.margin),
          sliver: lines != null
              ? _KeptInPlace(
                  lines: anchor,
                  sliver: SliverList.builder(
                    itemCount: rows + (leading == null ? 0 : 1),
                    findChildIndexCallback: findLine == null ? null : (key) => _find(key, style),
                    itemBuilder: (context, index) {
                      final Widget line;
                      if (leading case final leading? when index == 0) {
                        final inset = math.max(0.0, 16 - geometry.margin);
                        line = KeyedSubtree(
                          key: _leadingKey,
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: inset),
                            child: leading,
                          ),
                        );
                      } else {
                        line = lineBuilder!(context, index - (leading == null ? 0 : 1), style);
                      }
                      // The space between lines belongs to the line below, so a line found by its key
                      // brings its own.
                      return KeyedSubtree(
                        key: line.key,
                        child: Padding(
                          padding: EdgeInsets.only(top: index == 0 ? 0 : geometry.spacing),
                          child: line,
                        ),
                      );
                    },
                  ),
                )
              : SliverList.separated(
                  itemCount: rows,
                  separatorBuilder: (_, _) => SizedBox(height: geometry.spacing),
                  itemBuilder: (context, row) => Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var column = 0; column < geometry.count; column++) ...[
                        if (column > 0) SizedBox(width: geometry.spacing),
                        Expanded(
                          child: row * geometry.count + column < itemCount
                              ? itemBuilder(context, row * geometry.count + column, style)
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ],
                  ),
                ),
        );
        return grid;
      },
    );
  }
}

/// Shared cover ratio, language badge and typography for local and remote galleries.
class GalleryCardLayout extends StatelessWidget {
  const GalleryCardLayout({
    super.key,
    required this.style,
    required this.title,
    required this.artists,
    required this.language,
    required this.cover,
    this.category = '',
    this.categoryColor,
    this.pages,
    this.showsLanguage = true,
    this.tags = const [],
    this.marked = false,
  });

  /// The work's tags, shown only by the tag list.
  final List<String> tags;

  /// A mark sits on a tag-list row's top-right corner, so its title leaves room for it.
  final bool marked;

  final ArtworkCellStyle style;
  final String title;
  final String artists;
  final String language;
  final String category;
  final Color? categoryColor;

  /// Shown before the language, as “13 | korean”.
  final int? pages;
  final bool showsLanguage;
  final Widget cover;

  @override
  Widget build(BuildContext context) {
    return FeedTitleBuilder(title: title, video: false, enabled: style.showsTitle, builder: _layout);
  }

  /// [title] is the one shown: translated where comics mode turned it on.
  Widget _layout(BuildContext context, String title) {
    final textScale = MediaQuery.textScalerOf(context);
    final radius = style.radius(12);
    final chips = style.listsTags ? ComicsTagRow.chips(tags, style.savedTags) : const <ComicsTagChip>[];
    return Semantics(
      container: true,
      label: [title, artists, category, _pageText, language, for (final chip in chips) chip.name].where((part) => part.isNotEmpty).join(' · '),
      excludeSemantics: true,
      child: style.listsTags
          ? _row(context, chips, title)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRSuperellipse(
                  borderRadius: BorderRadius.circular(radius),
                  child: AspectRatio(
                    aspectRatio: 0.72,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        cover,
                        if (showsLanguage) Positioned(left: style.inset(6), right: style.inset(6), bottom: style.inset(6), child: _badges(context)),
                      ],
                    ),
                  ),
                ),
                if (style.showsTitle || style.showsArtists) ...[
                  SizedBox(height: style.inset(6)),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: style.inset(2)),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // One line, so cards side by side are all one height: a two-line title made its
                        // card taller than its neighbours and the covers in a strip no longer matched.
                        if (style.showsTitle)
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TegnalType.style(
                              style.fontSize(textScale.scale(15), minimum: 10),
                              weight: FontWeight.w500,
                              color: TegnalColors.label.resolveFrom(context),
                            ).copyWith(height: 1.2),
                            textScaler: TextScaler.noScaling,
                          ),
                        if (style.showsTitle && style.showsArtists) SizedBox(height: style.inset(2)),
                        // The artists' line keeps its room before they are known (and for a work that
                        // names none): a card that grew when its details arrived pushed every row under
                        // it down while the list was scrolled, which read as the list jittering.
                        if (style.showsArtists)
                          Text(
                            artists.isEmpty ? ' ' : artists,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TegnalType.style(style.fontSize(textScale.scale(12), minimum: 9), color: TegnalColors.secondaryLabel.resolveFrom(context)),
                            textScaler: TextScaler.noScaling,
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
    );
  }

  /// Cover on the left, everything that tells works apart beside it.
  Widget _row(BuildContext context, List<ComicsTagChip> chips, String title) {
    final accessibility = ArtworkGridGeometry.accessibilityText(MediaQuery.textScalerOf(context).scale(1));
    final coverWidth = accessibility ? ComicsTagRow.accessibilityCoverWidth : ComicsTagRow.coverWidth;
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final details = [_pageText, showsLanguage ? language : ''].where((part) => part.isNotEmpty).join(' · ');
    Widget categoryCapsule(String text) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: ShapeDecoration(color: categoryColor, shape: const StadiumBorder()),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TegnalType.style(11, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
      ),
    );
    // Every line keeps its room while the work's details are still on their way, so a row never
    // grows under the reader's eyes and pushes the rows below it down.
    Widget unseen(Widget child) => Visibility(visible: false, maintainSize: true, maintainAnimation: true, maintainState: true, child: child);
    final capsule = !style.showsCategory
        ? null
        : category.isEmpty
        ? unseen(categoryCapsule(' '))
        : categoryCapsule(category);
    final detail = Text(
      details.isEmpty ? ' ' : details,
      maxLines: accessibility ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: TegnalType.style(12, color: secondary),
    );
    final lines = <Widget>[
      if (style.showsTitle)
        Padding(
          padding: EdgeInsets.only(right: marked ? 26 : 0),
          child: Stack(
            children: [
              // Two lines tall, however long the title.
              unseen(Text('\n', maxLines: 2, style: TegnalType.style(15, weight: FontWeight.w600, color: label))),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TegnalType.style(15, weight: FontWeight.w600, color: label),
              ),
            ],
          ),
        ),
      if (style.showsArtists)
        Text(
          artists.isEmpty ? ' ' : artists,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TegnalType.style(12, color: secondary),
        ),
      // Large text puts the pages and language under the category instead of cutting them off.
      if (accessibility)
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [?capsule, if (capsule != null) const SizedBox(height: 4), detail],
        )
      else
        Stack(
          children: [
            // The category's height, kept before the category is known.
            if (capsule != null && category.isEmpty) capsule,
            Row(
              children: [
                if (capsule != null && category.isNotEmpty) ...[capsule, const SizedBox(width: 6)],
                Flexible(child: detail),
              ],
            ),
          ],
        ),
      Padding(
        padding: const EdgeInsets.only(top: 2),
        child: ComicsTagChips(chips: chips, width: style.width - coverWidth - 22),
      ),
    ];
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(12),
      child: ColoredBox(
        color: TegnalColors.secondaryBackground.resolveFrom(context),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: coverWidth,
              height: (coverWidth / 0.72).roundToDouble(),
              child: ClipRect(
                child: Stack(fit: StackFit.expand, children: [cover]),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 8, 10, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, spacing: 4, children: lines),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _badges(BuildContext context) {
    final showsCategory = style.showsCategory && category.isNotEmpty;
    return Row(
      children: [
        if (showsCategory)
          Flexible(
            child: _badge(context, category, background: categoryColor, foreground: const Color(0xFFFFFFFF)),
          ),
        const Spacer(),
        if (_pageCount != null || language.isNotEmpty) _badge(context, language, material: true, pages: _pageCount),
      ],
    );
  }

  int? get _pageCount => pages != null && pages! > 0 ? pages : null;
  String get _pageText => _pageCount == null ? '' : L10n.text('%@ pages', ['$_pageCount']);

  /// The cover badges' lettering, drawn with `TextScaler.noScaling`: bold, sized for the cell
  /// and the reader's text size. The downloaded check on saved works matches it.
  static TextStyle badgeTextStyle(BuildContext context, ArtworkCellStyle style, {required Color color}) =>
      TegnalType.style(style.fontSize(MediaQuery.textScalerOf(context).scale(11)), weight: FontWeight.w700, color: color);

  Widget _badge(BuildContext context, String text, {Color? background, Color? foreground, bool material = false, int? pages}) {
    final textStyle = badgeTextStyle(context, style, color: foreground ?? TegnalColors.label.resolveFrom(context));
    Widget words(String value) => Text(value, maxLines: 1, overflow: TextOverflow.clip, softWrap: false, style: textStyle, textScaler: TextScaler.noScaling);
    // The page count and the language share one badge, split by a thin line.
    final label = pages == null
        ? words(text)
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              words('$pages'),
              if (text.isNotEmpty) ...[
                SizedBox(width: style.inset(4)),
                Container(width: 1, height: (textStyle.fontSize ?? 11) * 0.85, color: TegnalColors.label.resolveFrom(context).withValues(alpha: 0.55)),
                SizedBox(width: style.inset(4)),
                words(text),
              ],
            ],
          );
    final padded = Padding(
      padding: EdgeInsets.symmetric(horizontal: style.inset(6), vertical: style.inset(2)),
      child: label,
    );
    if (!material) {
      return DecoratedBox(
        decoration: ShapeDecoration(color: background, shape: const StadiumBorder()),
        child: padded,
      );
    }
    // `.ultraThinMaterial`: a light frosted capsule over the cover.
    return ClipPath(
      clipper: const ShapeBorderClipper(shape: StadiumBorder()),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: CupertinoTheme.brightnessOf(context) == Brightness.dark ? const Color(0x99606060) : const Color(0x33FFFFFF),
          shape: const StadiumBorder(),
        ),
        child: padded,
      ),
    );
  }
}

/// `GalleryCategory.color`: distinct hues let a grid be scanned by category at a glance.
Color galleryCategoryColor(String type) => switch (GalleryCategory.key(type)) {
  'doujinshi' => const Color.from(alpha: 1, red: 0.80, green: 0.24, blue: 0.24),
  'manga' => const Color.from(alpha: 1, red: 0.86, green: 0.45, blue: 0.10),
  'artistcg' => const Color.from(alpha: 1, red: 0.72, green: 0.56, blue: 0.04),
  'gamecg' => const Color.from(alpha: 1, red: 0.20, green: 0.58, blue: 0.30),
  'imageset' => const Color.from(alpha: 1, red: 0.30, green: 0.36, blue: 0.80),
  'anime' => const Color.from(alpha: 1, red: 0.08, green: 0.56, blue: 0.62),
  'western' => const Color.from(alpha: 1, red: 0.45, green: 0.58, blue: 0.10),
  'non-h' => const Color.from(alpha: 1, red: 0.16, green: 0.46, blue: 0.82),
  'cosplay' => const Color.from(alpha: 1, red: 0.56, green: 0.30, blue: 0.76),
  'photo' => const Color.from(alpha: 1, red: 0.80, green: 0.30, blue: 0.56),
  _ => const Color.from(alpha: 1, red: 0.42, green: 0.42, blue: 0.42),
};

/// Keeps the lines on screen where they are while lines before them go away. A list that finds
/// its lines by key moves each kept line to its new place, but forgets where it was laid out and
/// would lay out every line from the first again; this puts each one back where it was, and the
/// list settles the room above when it is scrolled back to.
class LinesInPlace {
  _RenderKeptInPlace? _render;

  /// Call right before lines before the ones on screen go away.
  void hold() => _render?.hold();
}

class _KeptInPlace extends SingleChildRenderObjectWidget {
  const _KeptInPlace({required this.lines, required Widget sliver}) : super(child: sliver);
  final LinesInPlace? lines;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderKeptInPlace()..lines = lines;

  @override
  void updateRenderObject(BuildContext context, _RenderKeptInPlace renderObject) => renderObject.lines = lines;
}

class _RenderKeptInPlace extends RenderProxySliver {
  LinesInPlace? _lines;
  set lines(LinesInPlace? value) {
    if (identical(_lines, value)) return;
    if (identical(_lines?._render, this)) _lines!._render = null;
    _lines = value;
    value?._render = this;
  }

  Map<RenderBox, double>? _held;

  void hold() {
    final list = child;
    if (list is! RenderSliverMultiBoxAdaptor) return;
    final held = <RenderBox, double>{};
    for (var line = list.firstChild; line != null; line = list.childAfter(line)) {
      final offset = (line.parentData! as SliverMultiBoxAdaptorParentData).layoutOffset;
      if (offset != null) held[line] = offset;
    }
    _held = held;
  }

  @override
  void performLayout() {
    final held = _held, list = child;
    _held = null;
    if (held != null && list is RenderSliverMultiBoxAdaptor) {
      for (var line = list.firstChild; line != null; line = list.childAfter(line)) {
        final data = line.parentData! as SliverMultiBoxAdaptorParentData;
        data.layoutOffset ??= held[line];
      }
    }
    super.performLayout();
  }

  @override
  void dispose() {
    if (identical(_lines?._render, this)) _lines!._render = null;
    super.dispose();
  }
}
