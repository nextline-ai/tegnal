import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show setEquals;

import '../../core/addons/addon_models.dart';
import '../../core/content/content_environment.dart';
import '../../core/storage/app_database.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../../domain/models.dart';
import '../content/gallery_preview_models.dart';
import '../design/context_menu.dart';
import '../navigation/app_state.dart' show AppMode;
import '../design/pull_down_menu.dart' show anchorRectOf;
import '../design/tegnal_theme.dart';
import 'search_controls.dart' show selectorFill;

/// One tag as a tag-list row shows it.
class ComicsTagChip {
  const ComicsTagChip({required this.name, required this.category, required this.saved});
  final String name;
  final ArtworkTagCategory category;
  final bool saved;

  String get text => saved ? '★ $name' : name;
}

/// `ComicsTagRow`: what the tag list's rows measure and choose.
abstract final class ComicsTagRow {
  static const double minimumWidth = 340;
  static const double coverWidth = 116;
  static const double accessibilityCoverWidth = 88;
  static const double stripWidth = 130;
  static const lines = 3;

  /// The height the tag chips take at most: [lines] lines of pills 4 points apart.
  static double chipsHeight(double lineHeight, {required int lines}) {
    final count = math.max(1, lines);
    return count * (lineHeight.ceilToDouble() + 4) + (count - 1) * 4;
  }

  static String key(int kind, String name) => '$kind:${SavedCollectionKind.identity(name)}';

  static Set<String> savedKeys(List<ArtistMemo> values) => {for (final value in values) key(value.kind, value.name)};

  static const _order = [
    ArtworkTagCategory.series,
    ArtworkTagCategory.character,
    ArtworkTagCategory.female,
    ArtworkTagCategory.male,
    ArtworkTagCategory.general,
    ArtworkTagCategory.group,
    ArtworkTagCategory.metadata,
  ];

  /// Saved tags first, then what the work is from and about. Artists, language and type already
  /// have their own places in the row.
  static List<ComicsTagChip> chips(List<String> tags, Set<String> saved) {
    if (tags.isEmpty) return const [];
    final groups = ArtworkTagGroup.make(tags: tags, mode: AddonMode.comics);
    final all = <ComicsTagChip>[];
    for (final category in _order) {
      for (final group in groups.where((group) => group.category == category)) {
        for (final tag in group.tags) {
          final colon = tag.query.indexOf(':');
          final name = colon > 0 && colon < tag.query.length - 1 ? tag.query.substring(colon + 1) : tag.query;
          final kind = tag.category.savedKind.mangaKind;
          all.add(ComicsTagChip(name: tag.name, category: tag.category, saved: kind != null && saved.contains(key(kind, name))));
        }
      }
    }
    return [...all.where((chip) => chip.saved), ...all.where((chip) => !chip.saved)];
  }

  /// How many chips of these widths go into [lines] lines, leaving room for the "+N" that
  /// stands for the rest.
  static int shown({required List<double> widths, required double available, required double spacing, required double more, required int lines}) {
    bool fits(Iterable<double> items) {
      var line = 1;
      var x = 0.0;
      for (final width in items.map((item) => math.min(item, available))) {
        if (x > 0 && x + spacing + width > available) {
          line++;
          x = width;
        } else {
          x += (x > 0 ? spacing : 0) + width;
        }
      }
      return line <= lines;
    }

    if (fits(widths)) return widths.length;
    var count = 0;
    while (count < widths.length && fits([...widths.take(count + 1), more])) {
      count++;
    }
    return count;
  }
}

/// A row's tags: as many as fit, then how many more there are. They are read, not pressed, so
/// a tap anywhere on the row opens the work.
class ComicsTagChips extends StatelessWidget {
  const ComicsTagChips({super.key, required this.chips, required this.width});
  final List<ComicsTagChip> chips;
  final double width;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final accessibility = scaler.scale(1) >= 1.35;
    final style = DefaultTextStyle.of(context).style.merge(TegnalType.style(12));
    double measure(String text) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final width = painter.width.ceilToDouble() + 14;
      painter.dispose();
      return width;
    }

    final available = math.max(1.0, width);
    // No row shows more than this, however short its tags.
    final candidates = chips.take(30).toList();
    var count = ComicsTagRow.shown(
      widths: [for (final chip in candidates) measure(chip.text)],
      available: available,
      spacing: 4,
      more: measure('+999'),
      lines: accessibility ? 2 : ComicsTagRow.lines,
    );
    if (chips.length > candidates.length) count = math.min(count, candidates.length - 1);

    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final dark = CupertinoTheme.brightnessOf(context) == Brightness.dark;
    Widget pill(String text, Color color, {bool saved = false}) => Container(
      constraints: BoxConstraints(maxWidth: available),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: ShapeDecoration(
        color: color.withValues(alpha: color.a * (saved ? 0.28 : 0.12)),
        shape: const StadiumBorder(),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style.copyWith(color: color),
      ),
    );
    final line = TextPainter(
      text: TextSpan(text: 'Ag', style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final lineHeight = line.height;
    line.dispose();
    // As tall as its lines can be, tags or not yet: the row keeps one height from the start.
    return Container(
      width: available,
      constraints: BoxConstraints(minHeight: ComicsTagRow.chipsHeight(lineHeight, lines: accessibility ? 2 : ComicsTagRow.lines)),
      alignment: AlignmentDirectional.topStart,
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final chip in candidates.take(count)) pill(chip.text, (dark ? chip.category.color : chip.category.lightColor) ?? secondary, saved: chip.saved),
          if (chips.length > count) pill('+${chips.length - count}', secondary),
        ],
      ),
    );
  }
}

/// `GridColumnsButton`: a mode's list columns, chosen without leaving the list. In comics one
/// column is the tag list.
class GridColumnsButton extends StatelessWidget {
  /// Comics lists.
  const GridColumnsButton.comics({super.key, required ContentEnvironment this.content}) : mode = AppMode.manga, preferences = null;

  /// Image mode's lists, from the preferences that hold both libraries' grid settings.
  const GridColumnsButton.images({super.key, required Preferences this.preferences}) : mode = AppMode.booru, content = null;

  /// Video mode's lists.
  const GridColumnsButton.video({super.key, required Preferences this.preferences}) : mode = AppMode.video, content = null;

  final AppMode mode;
  final ContentEnvironment? content;
  final Preferences? preferences;

  /// Counts image and video grid changes, so their open lists redraw. Comics lists follow
  /// [ContentEnvironment] instead.
  static final changes = ValueNotifier<int>(0);

  /// Opens Settings' Appearance & Layout page of a mode; set by the app, which has what it reads.
  static void Function(BuildContext context, AppMode mode)? openSettings;

  String get _key => mode == AppMode.video ? 'video.grid_columns' : 'booru.grid_columns';
  int get _columns => content?.mangaColumns ?? preferences!.integer(_key).clamp(0, 5);

  void _choose(int value) {
    if (content case final content?) {
      content.mangaColumns = value;
    } else {
      preferences!.set(_key, value);
      changes.value++;
    }
  }

  void _open(BuildContext context) {
    ContextMenuAction columns(int value, String title, {String? subtitle}) =>
        ContextMenuAction(title: L10n.text(title), subtitle: subtitle, checked: _columns == value, onSelected: () => _choose(value));
    showActionMenu(
      context,
      anchor: anchorRectOf(context),
      actions: [
        columns(0, 'Automatic'),
        columns(1, '1 Column', subtitle: content?.mangaUsesLegacySingleColumn == false ? L10n.text('Tag List') : null),
        columns(2, '2 Columns'),
        columns(3, '3 Columns'),
        ContextMenuAction(
          title: L10n.text('Appearance & Layout'),
          icon: CupertinoIcons.gear,
          startsSection: true,
          onSelected: () {
            if (context.mounted) openSettings?.call(context, mode);
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Builder(
    builder: (context) => Semantics(
      button: true,
      identifier: 'grid.columns',
      label: L10n.text('Grid Columns'),
      onTap: () => _open(context),
      excludeSemantics: true,
      child: GestureDetector(
        key: const ValueKey('grid.columns'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _open(context),
        child: Container(
          width: 40,
          height: 40,
          decoration: ShapeDecoration(color: selectorFill(context), shape: const CircleBorder()),
          child: Icon(CupertinoIcons.square_grid_2x2, size: 19, color: TegnalColors.tint.resolveFrom(context)),
        ),
      ),
    ),
  );
}

/// For a screen with a comics work grid: redraws when the layout setting changes, and keeps the
/// saved tags its rows put first.
mixin ComicsListLayout<T extends StatefulWidget> on State<T> {
  ContentEnvironment get layoutContent;
  AppDatabase get layoutDatabase;

  (int, bool, bool)? _layout;
  Set<String>? _savedTagKeys;
  StreamSubscription<int>? _layoutWrites;
  late final ContentEnvironment _layoutSource;

  bool get listsTags => layoutContent.mangaListsTags;
  Set<String> get savedTagKeys => listsTags ? _savedTagKeys ??= _readSavedTags() : const {};

  Set<String> _readSavedTags() => ComicsTagRow.savedKeys(layoutDatabase.listArtists());

  @override
  void initState() {
    super.initState();
    _layoutSource = layoutContent;
    _layout = _chosenLayout;
    _layoutSource.addListener(_layoutChanged);
    _layoutWrites = layoutDatabase.changes.listen((_) {
      if (!mounted || !listsTags || _savedTagKeys == null) return;
      final next = _readSavedTags();
      if (!setEquals(next, _savedTagKeys)) setState(() => _savedTagKeys = next);
    });
  }

  (int, bool, bool) get _chosenLayout => (layoutContent.mangaColumns, layoutContent.mangaUsesLegacySingleColumn, layoutContent.showsMangaCategories);

  void _layoutChanged() {
    if (!mounted || _layout == _chosenLayout) return;
    setState(() {
      _layout = _chosenLayout;
      _savedTagKeys = null;
    });
  }

  @override
  void dispose() {
    _layoutSource.removeListener(_layoutChanged);
    _layoutWrites?.cancel();
    super.dispose();
  }
}
