import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/semantics.dart' show SemanticsBinding;
import 'package:flutter/services.dart';

import '../../core/storage/folder_arrangement.dart';
import '../../core/storage/media_arrangement.dart';
import '../../core/support/l10n.dart';
import '../../domain/models.dart';
import '../design/announce.dart';
import '../design/app_sheet.dart';
import '../design/context_menu.dart';
import '../design/glass.dart';
import '../design/grouped_form.dart';
import '../design/pull_down_menu.dart';
import '../design/tegnal_theme.dart';
import '../design/ios_controls.dart';
import '../navigation/app_header.dart' show ToolbarIconButton;
import 'search_controls.dart' show groupedNumber;

// `SavedFastScroll.swift`: fast scrolling through a long Saved folder, in all three modes. A handle
// on the trailing edge shows while the list scrolls and can be dragged through the whole folder,
// with a label beside it saying where it is (a group, a month, a letter, or "N / total"), and
// Quick Jump's Top, Bottom and Go to Group….

/// `FastScrollMap`: where the thumb sits and which line of the list it names. A line is a row of
/// cards or a group's strip.
abstract final class FastScrollMap {
  /// A list gets the handle once it is this many screens tall.
  static const minimumScreens = 4.0;

  static bool isLong({required double content, required double viewport}) => viewport > 0 && content >= viewport * minimumScreens;

  /// The line at a place along the list, 0 at its top and 1 at its bottom.
  static int index(double fraction, int count) {
    if (count <= 1) return 0;
    final clamped = fraction.isFinite ? fraction.clamp(0.0, 1.0) : 0.0;
    return math.min(count - 1, (clamped * (count - 1)).round());
  }

  /// Where a line is along the list.
  static double fractionOf(int index, int count) => count <= 1 ? 0 : index.clamp(0, count - 1) / (count - 1);

  /// How far a list is scrolled, from 0 to 1.
  static double scrolled({required double offset, required double content, required double viewport}) {
    final range = content - viewport;
    return range > 0 ? (offset / range).clamp(0.0, 1.0) : 0;
  }

  /// The thumb's top in a track of this height.
  static double thumbTop(double fraction, {required double track, required double thumb}) => math.max(0.0, track - thumb) * fraction.clamp(0.0, 1.0);

  /// The place along the list for a thumb whose centre is at [y] in its track.
  static double fractionAt(double y, {required double track, required double thumb}) {
    final range = track - thumb;
    return range > 0 ? ((y - thumb / 2) / range).clamp(0.0, 1.0) : 0;
  }

  /// A screen reader's swipe up or down on the handle: to the start of the next or previous label
  /// (a group, a month, a letter), or a twentieth of the list where lines are only counted.
  static int step(int index, {required bool forward, required int count, required String? Function(int index) heading}) {
    if (count <= 1) return 0;
    final from = index.clamp(0, count - 1);
    final current = heading(from);
    if (current == null) {
      final step = math.max(1, count ~/ 20);
      return (from + (forward ? step : -step)).clamp(0, count - 1);
    }
    if (forward) {
      var next = from + 1;
      while (next < count && heading(next) == current) {
        next++;
      }
      return math.min(next, count - 1);
    }
    // Back past the start of this label, then to the start of the one before it.
    var previous = from;
    while (previous >= 0 && heading(previous) == current) {
      previous--;
    }
    if (previous <= 0) return 0;
    final label = heading(previous);
    while (previous > 0 && heading(previous - 1) == label) {
      previous--;
    }
    return previous;
  }
}

/// `SavedScrollHeading`: the label beside the handle, a line's group or what the folder is sorted by.
abstract final class SavedScrollHeading {
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// "Mar 2026", "2026년 3월", "2026年3月", as iOS's year and abbreviated month read.
  static String monthTitle(int year, int month) => switch (L10n.language) {
    'ko' => '$year년 $month월',
    'ja' => '$year年$month月',
    _ => '${_months[month - 1]} $year',
  };

  static String? month(DateTime? date) => date == null ? null : monthTitle(date.year, date.month);

  /// The same from a saved date as the library keeps it, `2026-03-…`.
  static String? monthOfIso(String? iso) {
    if (iso == null || iso.length < 7) return null;
    final parts = iso.substring(0, 7).split('-');
    if (parts.length != 2) return null;
    final year = int.tryParse(parts[0]), month = int.tryParse(parts[1]);
    if (year == null || month == null || month < 1 || month > 12) return null;
    return monthTitle(year, month);
  }

  static const _choseong = ['ㄱ', 'ㄱ', 'ㄴ', 'ㄷ', 'ㄷ', 'ㄹ', 'ㅁ', 'ㅂ', 'ㅂ', 'ㅅ', 'ㅅ', 'ㅇ', 'ㅈ', 'ㅈ', 'ㅊ', 'ㅋ', 'ㅌ', 'ㅍ', 'ㅎ'];
  static final _letter = RegExp(r'\p{L}', unicode: true);
  static const _accents = {
    'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', //
    'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n', 'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', //
    'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ý': 'y', 'ÿ': 'y',
  };

  /// A title's first letter as Contacts shows it: a Korean syllable by its first consonant
  /// (ㄲ under ㄱ), a Latin letter without its accent, a digit or a sign as #.
  static String initial(String title) {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return '#';
    final rune = trimmed.runes.first;
    if (rune >= 0xAC00 && rune <= 0xD7A3) return _choseong[(rune - 0xAC00) ~/ 588];
    var first = String.fromCharCode(rune);
    if (!_letter.hasMatch(first)) return '#';
    // Full-width Latin letters read as their plain forms.
    if (rune >= 0xFF21 && rune <= 0xFF5A) first = String.fromCharCode(rune - 0xFEE0);
    final lower = first.toLowerCase();
    return (_accents[lower] ?? lower).toUpperCase();
  }

  /// A saved work's label for the folder's sort; null leaves the count.
  static String? work(Work work, FolderSort sort, {String? artist}) => switch (sort) {
    FolderSort.saved || FolderSort.savedOldest => monthOfIso(work.bookmarkedAt),
    FolderSort.title => initial(work.hasTitle ? work.title ?? '' : '${work.galleryId}'),
    FolderSort.artist => artist ?? FolderArrangement.unknownArtistName,
    FolderSort.recentlyRead => monthOfIso(work.lastOpenedAt),
  };

  /// An image's or a video's label for the folder's sort; null leaves the count.
  static String? media(MediaFacts facts, MediaSort sort, {DateTime? saved, String? artist}) => switch (sort) {
    MediaSort.saved || MediaSort.savedOldest => month(saved),
    MediaSort.title => initial(facts.title),
    MediaSort.artist => artist ?? FolderArrangement.unknownArtistName,
    MediaSort.score || MediaSort.longest => null,
  };
}

/// `FastScrollEntries`: a long list's lines from top to bottom, as the fast scroller moves through them.
class FastScrollEntries {
  const FastScrollEntries({required this.before, required this.total, required this.heading});

  /// How many items come before each line, for "N / total".
  final List<int> before;
  final int total;

  /// A line's label: its group, or what the list is sorted by. Null shows its place in the count.
  final String? Function(int index) heading;

  int get count => before.length;
  static final empty = FastScrollEntries(before: const [], total: 0, heading: (_) => null);

  String position(int index) =>
      index < 0 || index >= count ? '' : L10n.text('fastScroll.count', [groupedNumber(before[index] + 1), groupedNumber(total)]);

  String title(int index) => index < 0 || index >= count ? '' : heading(index) ?? position(index);

  /// What a screen reader reads for the handle: the label, and the place when the label is not it.
  String semanticsValue(int index) {
    if (index < 0 || index >= count) return '';
    final label = heading(index);
    return label == null ? position(index) : '$label, ${position(index)}';
  }

  /// A comics folder grouped into rows (`WorkRow`): a group's strip is labelled by the group.
  factory FastScrollEntries.workRows(List<WorkRow> rows, FolderSort sort) {
    final before = <int>[];
    final firsts = <Work>[];
    var total = 0;
    for (final row in rows) {
      before.add(total);
      final works = row.cards ?? row.group!.works;
      total += works.length;
      firsts.add(works.first);
    }
    final artists = sort == FolderSort.artist ? _primaryArtists(firsts) : const <int, String>{};
    return FastScrollEntries(
      before: before,
      total: total,
      heading: (index) => rows[index].group?.title ?? SavedScrollHeading.work(firsts[index], sort, artist: artists[firsts[index].galleryId]),
    );
  }

  /// A comics list of cards, labelled one line per row of [columns] works.
  factory FastScrollEntries.works(List<Work> works, FolderSort sort, {int columns = 1}) {
    final perRow = math.max(1, columns);
    final artists = sort == FolderSort.artist ? _primaryArtists(works) : const <int, String>{};
    return FastScrollEntries(
      before: [for (var start = 0; start < works.length; start += perRow) start],
      total: works.length,
      heading: (index) {
        final work = works[index * perRow];
        return SavedScrollHeading.work(work, sort, artist: artists[work.galleryId]);
      },
    );
  }

  static Map<int, String> _primaryArtists(List<Work> works) {
    final names = FolderArrangement.primaryNames(works, (work) => work.folderArtistNames);
    return {
      for (var index = 0; index < works.length; index++)
        if (names[index] case final name?) works[index].galleryId: name.name,
    };
  }

  /// An image or video folder grouped into rows (`MediaRow`).
  static FastScrollEntries mediaRows<T>(List<MediaRow<T>> rows, String? Function(T item) heading) {
    final before = <int>[];
    var total = 0;
    for (final row in rows) {
      before.add(total);
      total += (row.cards ?? row.group!.items).length;
    }
    return FastScrollEntries(
      before: before,
      total: total,
      heading: (index) {
        final row = rows[index];
        if (row.group case final group?) return group.title;
        final cards = row.cards!;
        return cards.isEmpty ? null : heading(cards.first);
      },
    );
  }

  /// An image or video list of cards, labelled one line per row of [columns] items.
  static FastScrollEntries mediaItems<T>(List<T> items, String? Function(T item) heading, {int columns = 1}) {
    final perRow = math.max(1, columns);
    return FastScrollEntries(
      before: [for (var start = 0; start < items.length; start += perRow) start],
      total: items.length,
      heading: (index) => heading(items[index * perRow]),
    );
  }

  /// The label maker for an image or video folder's sort: artists are named as the folder's own
  /// order names them (the name most of its items share).
  static String? Function(T item) mediaHeading<T>(
    List<T> items,
    MediaSort? sort, {
    required MediaFacts Function(T item) facts,
    required String Function(T item) id,
    DateTime? Function(T item)? saved,
  }) {
    if (sort == null) return (_) => null;
    final known = <String, MediaFacts>{};
    final all = [for (final item in items) facts(item)];
    for (var index = 0; index < items.length; index++) {
      known[id(items[index])] = all[index];
    }
    final artists = <String, String>{};
    if (sort == MediaSort.artist) {
      final names = FolderArrangement.primaryNamesOf([for (final fact in all) fact.artists]);
      for (var index = 0; index < items.length; index++) {
        if (names[index] case final name?) artists[id(items[index])] = name.name;
      }
    }
    return (item) => SavedScrollHeading.media(
      known[id(item)] ?? const MediaFacts(artists: []),
      sort,
      saved: saved?.call(item),
      artist: artists[id(item)],
    );
  }
}

/// `FastScrollSource`: what a list offers its fast scroller. Its lines are worked out only when the
/// handle is used or read, since a grouped grid's rows depend on its columns; [key] says when
/// they have changed. [bottom] is the room the tab bar or the player takes under the list.
class FastScrollSource {
  const FastScrollSource({required this.key, required this.entries, this.bottom = 0});
  final int Function() key;
  final FastScrollEntries Function() entries;
  final double bottom;
}

/// The columns a grid last laid out, read where the grid's order is needed outside it: a grouped
/// folder's rows, or the order a viewer steps through.
class GridColumnsMemo {
  int value = 2;
}

/// `FastScroller`: the handle on a long list's trailing edge. It shows while the list scrolls;
/// held, it says where it is and moves the list as it is dragged, so a long folder is crossed in
/// one movement. A screen reader adjusts it a label at a time.
class FastScroller extends StatefulWidget {
  const FastScroller({super.key, required this.controller, required this.source, this.began, this.ended});
  final ScrollController controller;
  final FastScrollSource source;
  final VoidCallback? began;
  final VoidCallback? ended;

  static const thumbHeight = 46.0;
  static const hitWidth = 34.0;
  static const hitHeight = 64.0;

  @override
  State<FastScroller> createState() => _FastScrollerState();
}

class _FastScrollerState extends State<FastScroller> {
  bool _long = false;
  bool _shown = false;
  bool _dragging = false;
  bool _moved = false;
  double _fraction = 0;
  double _grab = 0;
  double _dragStart = 0;
  double? _lastOffset;
  int _lastIndex = -1;
  String _label = '';
  Timer? _hide;
  int? _cachedKey;
  FastScrollEntries _cached = FastScrollEntries.empty;

  FastScrollEntries get _entries {
    final key = widget.source.key();
    if (key != _cachedKey) {
      _cachedKey = key;
      _cached = widget.source.entries();
    }
    return _cached;
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_scrolled);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrolled());
  }

  @override
  void didUpdateWidget(FastScroller old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_scrolled);
      widget.controller.addListener(_scrolled);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_scrolled);
    _hide?.cancel();
    super.dispose();
  }

  void _scrolled() {
    if (!mounted || !widget.controller.hasClients) return;
    final position = widget.controller.position;
    if (!position.hasContentDimensions || !position.hasViewportDimension) return;
    final viewport = position.viewportDimension;
    final long = FastScrollMap.isLong(content: position.maxScrollExtent + viewport, viewport: viewport);
    final offset = position.pixels;
    final moved = _lastOffset != null && (offset - _lastOffset!).abs() > 0.5;
    _lastOffset = offset;
    if (_dragging) return;
    final fraction = FastScrollMap.scrolled(offset: offset, content: position.maxScrollExtent + viewport, viewport: viewport);
    if (long != _long || (long && (fraction - _fraction).abs() > 0.0005) || (long && moved && !_shown)) {
      setState(() {
        _long = long;
        _fraction = fraction;
        if (long && moved) _shown = true;
      });
    }
    // Shown while the list moves, as the system's indicator is; a list growing as it lays out is not a scroll.
    if (long && moved) _scheduleHide();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(milliseconds: 1500), () {
      if (mounted && !_dragging) setState(() => _shown = false);
    });
  }

  void _down(double y, double track) {
    final top = FastScrollMap.thumbTop(_fraction, track: track, thumb: FastScroller.thumbHeight);
    final entries = _entries;
    // The thumb stays under the finger where it was taken hold of.
    _grab = y - (top + FastScroller.thumbHeight / 2);
    _dragStart = y;
    _moved = false;
    _hide?.cancel();
    setState(() {
      _dragging = true;
      _lastIndex = FastScrollMap.index(_fraction, entries.count);
      _label = entries.title(_lastIndex);
    });
    widget.began?.call();
  }

  void _drag(double y, double track) {
    if (!_dragging) return;
    // A touch that has not moved only shows where the list is.
    if (!_moved && (y - _dragStart).abs() < 3) return;
    _moved = true;
    final fraction = FastScrollMap.fractionAt(y - _grab, track: track, thumb: FastScroller.thumbHeight);
    setState(() => _fraction = fraction);
    _jump(fraction);
    final entries = _entries;
    final index = FastScrollMap.index(fraction, entries.count);
    if (index == _lastIndex) return;
    _lastIndex = index;
    final label = entries.title(index);
    if (label != _label) {
      setState(() => _label = label);
      unawaited(HapticFeedback.selectionClick());
    }
  }

  void _jump(double fraction) {
    final controller = widget.controller;
    if (!controller.hasClients) return;
    final position = controller.position;
    controller.jumpTo((position.maxScrollExtent * fraction).clamp(position.minScrollExtent, position.maxScrollExtent));
  }

  void _up() {
    if (!_dragging) return;
    setState(() {
      _dragging = false;
      _shown = true;
    });
    _lastIndex = -1;
    _scheduleHide();
    widget.ended?.call();
  }

  void _adjust(bool forward) {
    final entries = _entries;
    if (entries.count == 0) return;
    final current = FastScrollMap.index(_fraction, entries.count);
    final index = FastScrollMap.step(current, forward: forward, count: entries.count, heading: entries.heading);
    final fraction = FastScrollMap.fractionOf(index, entries.count);
    setState(() => _fraction = fraction);
    _jump(fraction);
    announce(context, entries.semanticsValue(index));
  }

  @override
  Widget build(BuildContext context) {
    if (!_long) return const SizedBox.shrink();
    final visible = _shown || _dragging;
    final label = TegnalColors.label.resolveFrom(context);
    final entries = _entries;
    final index = FastScrollMap.index(_fraction, entries.count);
    final reading = SemanticsBinding.instance.semanticsEnabled;
    return LayoutBuilder(
      builder: (context, constraints) {
        final track = constraints.maxHeight;
        final top = FastScrollMap.thumbTop(_fraction, track: track, thumb: FastScroller.thumbHeight);
        final hitTop = top - (FastScroller.hitHeight - FastScroller.thumbHeight) / 2;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: FastScroller.hitWidth,
              child: Semantics(
                container: true,
                identifier: 'fastScroll',
                label: L10n.text('fastScroll.label'),
                hint: L10n.text('fastScroll.hint'),
                // Worked out only for a screen reader: each step looks along the labels.
                value: reading ? entries.semanticsValue(index) : null,
                increasedValue: reading ? entries.semanticsValue(FastScrollMap.step(index, forward: true, count: entries.count, heading: entries.heading)) : null,
                decreasedValue: reading ? entries.semanticsValue(FastScrollMap.step(index, forward: false, count: entries.count, heading: entries.heading)) : null,
                onIncrease: () => _adjust(true),
                onDecrease: () => _adjust(false),
                child: const SizedBox.expand(),
              ),
            ),
            Positioned(
              right: 0,
              top: hitTop,
              width: FastScroller.hitWidth,
              height: FastScroller.hitHeight,
              child: ExcludeSemantics(
                child: IgnorePointer(
                  ignoring: !visible,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragDown: (details) => _down(details.localPosition.dy + hitTop, track),
                    onVerticalDragUpdate: (details) => _drag(details.localPosition.dy + hitTop, track),
                    onVerticalDragEnd: (_) => _up(),
                    onVerticalDragCancel: _up,
                    child: AnimatedOpacity(
                      opacity: visible ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Padding(
                          padding: const EdgeInsets.only(right: 3),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            width: _dragging ? 10 : 6,
                            height: FastScroller.thumbHeight,
                            decoration: ShapeDecoration(
                              color: label.withValues(alpha: _dragging ? 0.62 : 0.4),
                              shape: const StadiumBorder(),
                              shadows: const [BoxShadow(color: Color(0x2E000000), blurRadius: 2, offset: Offset(0, 1))],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (_dragging && _label.isNotEmpty)
              Positioned(
                right: FastScroller.hitWidth + 6,
                top: top + FastScroller.thumbHeight / 2 - 20,
                height: 40,
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: Glass.capsule(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            _label,
                            maxLines: 1,
                            style: TegnalType.style(17, weight: FontWeight.w600, color: label).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// `SavedJumpMenu`: Saved's Quick Jump in every mode, in the place and shape of Explore's
/// ([ExploreJumpMenu]): the top, the bottom, a group of a grouped folder, and the months things
/// were saved in. Saved's lists have no pages, so there is no Go to Page….
class SavedJumpMenu extends StatelessWidget {
  const SavedJumpMenu({super.key, required this.enabled, required this.top, required this.bottom, this.groups, this.savedDate, this.size = 22});
  final bool enabled;
  final VoidCallback top;
  final VoidCallback bottom;

  /// Offered when the folder is grouped.
  final VoidCallback? groups;
  final VoidCallback? savedDate;
  final double size;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (buttonContext) => ToolbarIconButton(
      label: L10n.text('Quick Jump'),
      icon: CupertinoIcons.arrow_up_arrow_down,
      size: size,
      onPressed: !enabled
          ? null
          : () => showActionMenu(
              buttonContext,
              anchor: anchorRectOf(buttonContext),
              actions: [
                ContextMenuAction(title: L10n.text('Jump to Top'), icon: CupertinoIcons.arrow_up_to_line, onSelected: top),
                ContextMenuAction(title: L10n.text('Jump to Bottom'), icon: CupertinoIcons.arrow_down_to_line, onSelected: bottom),
                if (groups case final groups?) ContextMenuAction(title: L10n.text('Go to Group…'), icon: CupertinoIcons.person_crop_rectangle, onSelected: groups),
                if (savedDate case final savedDate?) ContextMenuAction(title: L10n.text('Browse by Saved Date'), icon: CupertinoIcons.calendar, onSelected: savedDate),
              ],
            ),
    ),
  );
}

/// `SavedGroupDestination`: one group of a grouped folder, as Go to Group… lists it. [line] is
/// the group's place among the grid's rows.
class SavedGroupDestination {
  const SavedGroupDestination({required this.id, required this.title, required this.count, required this.line});
  final String id;
  final String title;
  final int count;
  final int line;

  static List<SavedGroupDestination> workRows(List<WorkRow> rows) => [
    for (var index = 0; index < rows.length; index++)
      if (rows[index].group case final group?) SavedGroupDestination(id: group.id, title: group.title, count: group.works.length, line: index),
  ];

  static List<SavedGroupDestination> mediaRows<T>(List<MediaRow<T>> rows) => [
    for (var index = 0; index < rows.length; index++)
      if (rows[index].group case final group?) SavedGroupDestination(id: group.id, title: group.title, count: group.items.length, line: index),
  ];
}

/// Scrolls a grouped grid to one of its rows: to the row itself once it is built, and until then
/// to where it would be along the list, which builds only the rows on screen there.
Future<void> jumpToLine(ScrollController controller, {required int line, required int count, GlobalKey? key}) async {
  final built = key?.currentContext;
  if (built != null) {
    await Scrollable.ensureVisible(built, duration: const Duration(milliseconds: 250), curve: Curves.easeInOut);
    return;
  }
  if (!controller.hasClients) return;
  final position = controller.position;
  controller.jumpTo((position.maxScrollExtent * FastScrollMap.fractionOf(line, count)).clamp(position.minScrollExtent, position.maxScrollExtent));
  final completer = Completer<void>();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final context = key?.currentContext;
    if (context != null && context.mounted) {
      unawaited(Scrollable.ensureVisible(context, duration: const Duration(milliseconds: 250)).whenComplete(completer.complete));
    } else {
      completer.complete();
    }
  });
  return completer.future;
}

/// `SavedGroupJumpView`: Go to Group…, a grouped folder's groups in the order it shows them,
/// searchable by name. Answers the group chosen.
class SavedGroupJumpView extends StatefulWidget {
  const SavedGroupJumpView({super.key, required this.groups, required this.countText, required this.controller});
  final List<SavedGroupDestination> groups;
  final String Function(int count) countText;
  final ScrollController controller;

  static Future<SavedGroupDestination?> show(BuildContext context, {required List<SavedGroupDestination> groups, required String Function(int count) countText}) =>
      showAppSheet<SavedGroupDestination>(
        context,
        grabber: true,
        builder: (context, controller) => SavedGroupJumpView(groups: groups, countText: countText, controller: controller),
      );

  @override
  State<SavedGroupJumpView> createState() => _SavedGroupJumpViewState();
}

class _SavedGroupJumpViewState extends State<SavedGroupJumpView> {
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

  List<SavedGroupDestination> get _shown {
    final words = _query.text.toLowerCase().split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList();
    if (words.isEmpty) return widget.groups;
    return [
      for (final group in widget.groups)
        if (words.every(group.title.toLowerCase().contains)) group,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final shown = _shown;
    return ScrollEdgeSheet(
      bar: SheetNavigationBar(
        title: L10n.text('Go to Group'),
        leading: GlassTextButton(label: L10n.text('Close'), onPressed: () => Navigator.of(context).pop()),
      ),
      child: CustomScrollView(
        controller: widget.controller,
        slivers: [
          const SliverToBoxAdapter(child: SizedBox(height: 76 + 4)),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: QuietSearchField(child: CupertinoSearchTextField(controller: _query, placeholder: L10n.text('Search Groups'))),
            ),
          ),
          if (shown.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 40),
                child: Center(
                  child: Text(L10n.text("No results for '%@'", [_query.text]), style: TegnalType.style(15, color: secondary)),
                ),
              ),
            )
          else
            SliverList.builder(
              itemCount: shown.length,
              itemBuilder: (context, index) {
                final group = shown[index];
                return Semantics(
                  identifier: 'groupJump.${group.id}',
                  button: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => Navigator.of(context).pop(group),
                    child: FormRow(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Expanded(child: Text(group.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
                            const SizedBox(width: 8),
                            Text(widget.countText(group.count), style: TegnalType.style(17, color: secondary)),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          SliverToBoxAdapter(child: SizedBox(height: 32 + MediaQuery.paddingOf(context).bottom)),
        ],
      ),
    );
  }
}
