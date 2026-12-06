import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/storage/folder_arrangement.dart';
import '../../core/storage/media_arrangement.dart';
import '../../core/support/l10n.dart';
import '../../domain/models.dart';
import '../content/author_runs.dart';
import '../design/tegnal_theme.dart';
import '../settings/automatic_backups_view.dart' show AutomaticBackupText;
import '../works/artwork_grid.dart';
import '../works/comics_tag_row.dart';
import '../works/search_controls.dart';

extension FolderSortWords on FolderSort {
  String get title => switch (this) {
    FolderSort.saved => L10n.text('folder.sort.saved'),
    FolderSort.savedOldest => L10n.text('folder.sort.savedOldest'),
    FolderSort.artist => L10n.text('folder.sort.artist'),
    FolderSort.title => L10n.text('folder.sort.title'),
    FolderSort.recentlyRead => L10n.text('folder.sort.recentlyRead'),
  };
}

extension FolderGroupingWords on FolderGrouping {
  String get title => switch (this) {
    FolderGrouping.auto => L10n.text('folder.group.auto'),
    FolderGrouping.none => L10n.text('folder.group.none'),
    FolderGrouping.artist => L10n.text('folder.group.artist'),
    FolderGrouping.story => L10n.text('folder.group.story'),
    FolderGrouping.series => L10n.text('folder.group.series'),
  };

  /// The choice's icon in the menu.
  IconData get icon => switch (this) {
    FolderGrouping.auto => CupertinoIcons.wand_stars,
    FolderGrouping.none => CupertinoIcons.square_grid_2x2,
    FolderGrouping.artist => CupertinoIcons.rectangle_stack_person_crop,
    FolderGrouping.story => CupertinoIcons.book,
    FolderGrouping.series => CupertinoIcons.rectangle_stack,
  };

  /// A group's icon over its strip: an automatic group is one artist's or one circle's works.
  IconData get groupIcon => this == FolderGrouping.auto ? FolderGrouping.artist.icon : icon;
}

/// `FolderArrangementMenus`: the sort and group menus over a folder's works, beside its category.
class FolderArrangementMenus extends StatelessWidget {
  const FolderArrangementMenus({super.key, required this.arrangement, required this.change});
  final FolderArrangement arrangement;
  final ValueChanged<FolderArrangement> change;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      BrowseFilterMenu<FolderSort>(
        key: const ValueKey('works.sort'),
        title: arrangement.sort.title,
        semanticLabel: L10n.text('folder.sort.label', [arrangement.sort.title]),
        icon: CupertinoIcons.arrow_up_arrow_down,
        options: [for (final sort in FolderSort.values) (sort, sort.title)],
        selected: arrangement.sort,
        onSelected: (sort) => change(arrangement.copyWith(sort: sort)),
      ),
      const SizedBox(width: 8),
      BrowseFilterMenu<FolderGrouping>(
        key: const ValueKey('works.group'),
        title: arrangement.grouping == FolderGrouping.none ? L10n.text('folder.group.menu') : arrangement.grouping.title,
        semanticLabel: L10n.text('folder.group.label', [arrangement.grouping.title]),
        icon: arrangement.grouping.icon,
        options: [for (final grouping in FolderGrouping.values) (grouping, grouping.title)],
        selected: arrangement.grouping,
        onSelected: (grouping) => change(arrangement.copyWith(grouping: grouping)),
      ),
    ],
  );
}

/// `WorkGroupStrip`: one group as the comics feed shows an artist's run: a heading that opens the
/// group's page over a sideways strip of its first works, ending in a More tile when there are more.
class WorkGroupStrip extends StatelessWidget {
  const WorkGroupStrip({super.key, required this.group, required this.style, required this.open, required this.card});
  final WorkGroup group;
  final ArtworkCellStyle style;
  final VoidCallback open;
  final Widget Function(Work work, ArtworkCellStyle style) card;

  /// A strip never lays out more than this; the rest are on the group's page.
  static const shownLimit = 20;

  @override
  Widget build(BuildContext context) {
    final shown = math.min(group.works.length, shownLimit);
    final more = group.works.length - shown;
    return AuthorRunCard(
      artist: group.title,
      count: group.works.length,
      cardCount: shown,
      style: style,
      openArtist: open,
      icon: group.grouping.groupIcon,
      caption: caption(group),
      hint: L10n.text('folder.group.openHint'),
      showsArtists: group.grouping == FolderGrouping.series,
      card: (index, strip) => card(group.works[index], strip),
      trailing: more > 0 ? (strip) => _MoreTile(count: more, style: strip, open: open, aspectRatio: 0.72, identifier: 'works.group.more') : null,
    );
  }

  static String caption(WorkGroup group, {DateTime? now}) {
    final count = L10n.text('%@ works', [grouped(group.works.length)]);
    final date = DateTime.tryParse(group.lastSaved);
    if (date == null) return count;
    return '$count · ${L10n.text('folder.group.lastSaved', [AutomaticBackupText.age(date, now: now)])}';
  }

  static String grouped(int value) => '$value'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
}

class _MoreTile extends StatelessWidget {
  const _MoreTile({required this.count, required this.style, required this.open, required this.aspectRatio, required this.identifier});
  final int count;
  final ArtworkCellStyle style;
  final VoidCallback open;

  /// The card ratio of the library's thumbnails.
  final double aspectRatio;
  final String identifier;

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    return Semantics(
      button: true,
      identifier: identifier,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: open,
        child: AspectRatio(
          aspectRatio: aspectRatio,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: CupertinoColors.tertiarySystemFill.resolveFrom(context),
              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(math.max(8, style.radius(12)))),
            ),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.chevron_right_circle_fill, size: 28, color: tint),
                  const SizedBox(height: 6),
                  Text(
                    L10n.text('folder.group.more'),
                    style: TegnalType.style(15, weight: FontWeight.w600, color: tint),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    L10n.text('folder.group.moreCount', [WorkGroupStrip.grouped(count)]),
                    style: TegnalType.style(12, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

extension MediaSortWords on MediaSort {
  String title(MediaLibrary library) => switch (this) {
    MediaSort.saved => L10n.text('folder.sort.saved'),
    MediaSort.savedOldest => L10n.text('folder.sort.savedOldest'),
    MediaSort.artist => L10n.text(library == MediaLibrary.videos ? 'folder.sort.uploader' : 'folder.sort.artist'),
    MediaSort.title => L10n.text('folder.sort.title'),
    MediaSort.score => L10n.text('folder.sort.score'),
    MediaSort.longest => L10n.text('folder.sort.longest'),
  };
}

extension MediaGroupingWords on MediaGrouping {
  String title(MediaLibrary library) => switch (this) {
    MediaGrouping.auto => L10n.text('folder.group.auto'),
    MediaGrouping.none => L10n.text('folder.group.none'),
    MediaGrouping.artist => L10n.text(library == MediaLibrary.videos ? 'folder.group.uploader' : 'folder.group.artist'),
    MediaGrouping.series => L10n.text('folder.group.series'),
    MediaGrouping.story => L10n.text('folder.group.story'),
  };

  /// The choice's icon in the menu.
  IconData get icon => switch (this) {
    MediaGrouping.auto => CupertinoIcons.wand_stars,
    MediaGrouping.none => CupertinoIcons.square_grid_2x2,
    MediaGrouping.artist => CupertinoIcons.rectangle_stack_person_crop,
    MediaGrouping.series => CupertinoIcons.rectangle_stack,
    MediaGrouping.story => CupertinoIcons.book,
  };

  /// A group's icon over its strip: an automatic group is one artist's or uploader's items.
  IconData get groupIcon => this == MediaGrouping.auto ? MediaGrouping.artist.icon : icon;
}

/// `MediaArrangementMenus`: the sort and group menus over an image or video folder, as comics
/// folders show them.
class MediaArrangementMenus extends StatelessWidget {
  const MediaArrangementMenus({super.key, required this.library, required this.arrangement, required this.change});
  final MediaLibrary library;
  final MediaArrangement arrangement;
  final ValueChanged<MediaArrangement> change;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      BrowseFilterMenu<MediaSort>(
        key: ValueKey('${library.name}.sort'),
        title: arrangement.sort.title(library),
        semanticLabel: L10n.text('folder.sort.label', [arrangement.sort.title(library)]),
        icon: CupertinoIcons.arrow_up_arrow_down,
        options: [for (final sort in library.sorts) (sort, sort.title(library))],
        selected: arrangement.sort,
        onSelected: (sort) => change(arrangement.copyWith(sort: sort)),
      ),
      const SizedBox(width: 8),
      BrowseFilterMenu<MediaGrouping>(
        key: ValueKey('${library.name}.group'),
        title: arrangement.grouping == MediaGrouping.none ? L10n.text('folder.group.menu') : arrangement.grouping.title(library),
        semanticLabel: L10n.text('folder.group.label', [arrangement.grouping.title(library)]),
        icon: arrangement.grouping.icon,
        options: [for (final grouping in library.groupings) (grouping, grouping.title(library))],
        selected: arrangement.grouping,
        onSelected: (grouping) => change(arrangement.copyWith(grouping: grouping)),
      ),
    ],
  );
}

/// `MediaGroupStrip`: one image or video group as a comics folder shows one: a heading that opens
/// the group's page over a sideways strip of its first items, ending in a More tile when there
/// are more.
class MediaGroupStrip<T> extends StatelessWidget {
  const MediaGroupStrip({
    super.key,
    required this.group,
    required this.library,
    required this.ratio,
    required this.style,
    required this.open,
    required this.card,
  });
  final MediaGroup<T> group;
  final MediaLibrary library;

  /// The card ratio of the library's thumbnails, for the More tile.
  final double ratio;
  final ArtworkCellStyle style;
  final VoidCallback open;
  final Widget Function(T item, ArtworkCellStyle style) card;

  @override
  Widget build(BuildContext context) {
    final shown = math.min(group.items.length, WorkGroupStrip.shownLimit);
    final more = group.items.length - shown;
    return Semantics(
      container: true,
      identifier: '${library.name}.group.${group.key}',
      child: AuthorRunCard(
        artist: group.title,
        count: group.items.length,
        cardCount: shown,
        style: style,
        openArtist: open,
        icon: group.grouping.groupIcon,
        caption: L10n.text(library == MediaLibrary.videos ? '%@ videos' : '%@ images', [WorkGroupStrip.grouped(group.items.length)]),
        hint: L10n.text('folder.group.openHint'),
        // A single column of wide video cards leaves the next card peeking in, so the strip reads as one.
        cardWidth: style.columns == 1 ? style.stripWidth * 0.78 : null,
        card: (index, strip) => card(group.items[index], strip),
        trailing: more > 0 ? (strip) => _MoreTile(count: more, style: strip, open: open, aspectRatio: ratio, identifier: '${library.name}.group.more') : null,
      ),
    );
  }
}

/// `WorksSkeleton`: grey cards in the grid's shape while a folder is read, instead of a
/// "No Works" that is not true.
class WorksSkeletonSliver extends StatefulWidget {
  const WorksSkeletonSliver({super.key, required this.preferences});
  final ArtworkGridPreferences preferences;

  @override
  State<WorksSkeletonSliver> createState() => _WorksSkeletonSliverState();
}

class _WorksSkeletonSliverState extends State<WorksSkeletonSliver> with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 800))..repeat(reverse: true);
  late final _opacity = Tween<double>(begin: 1, end: 0.55).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut));

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fill = CupertinoColors.secondarySystemFill.resolveFrom(context);
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: ShapeDecoration(color: fill, shape: const StadiumBorder()),
    );
    return SliverIgnorePointer(
      sliver: SliverFadeTransition(
        opacity: _opacity,
        sliver: ArtworkGridSliver(
          itemCount: 8,
          preferences: widget.preferences,
          itemBuilder: (context, index, style) {
            final coverWidth = ArtworkGridGeometry.accessibilityText(MediaQuery.textScalerOf(context).scale(1))
                ? ComicsTagRow.accessibilityCoverWidth
                : ComicsTagRow.coverWidth;
            final cell = style.listsTags
                // A row's shape: the cover, then bars where its title, artist and tags will be.
                ? ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(12),
                    child: ColoredBox(
                      color: TegnalColors.secondaryBackground.resolveFrom(context),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: coverWidth,
                            height: (coverWidth / 0.72).roundToDouble(),
                            child: ColoredBox(color: fill),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(0, 10, 10, 8),
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 10, children: [bar(150, 13), bar(90, 10), bar(120, 10)]),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipRSuperellipse(
                        borderRadius: BorderRadius.circular(style.radius(12)),
                        child: AspectRatio(aspectRatio: 0.72, child: ColoredBox(color: fill)),
                      ),
                      if (style.showsTitle) ...[SizedBox(height: style.inset(6) + 2), bar(style.width * 0.7, style.fontSize(13, minimum: 9))],
                      if (style.showsArtists) ...[SizedBox(height: style.inset(4) + 2), bar(style.width * 0.4, style.fontSize(10, minimum: 8))],
                    ],
                  );
            // The whole skeleton reads as one "Loading".
            return index == 0
                ? Semantics(label: L10n.text('Loading'), identifier: 'works.loading', excludeSemantics: true, child: cell)
                : ExcludeSemantics(child: cell);
          },
        ),
      ),
    );
  }
}
