import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../../core/censor/censor_settings.dart';
import '../../core/censor/censor_models.dart';
import '../../core/content/content_errors.dart';
import '../../core/content/gallery_content.dart';
import '../../core/support/l10n.dart';
import 'image_translation.dart';
import 'page_image_store.dart';
import 'reader_long_page.dart';
import 'reader_models.dart';
import 'reader_translation.dart';
import 'reader_translation_skeleton.dart';

/// How a page reports a tap: the horizontal position as a fraction of the reader's width.
typedef ReaderTap = void Function(double x);

/// The pages a reader shows at once (`ReaderLayout.count`), never fewer than one.
int readerSpreadCount(int pagesPerSpread) => math.max(1, math.min(4, pagesPerSpread));

/// `ReaderPager`: one spread per screen, swiped horizontally (optionally right to left) or vertically.
class ReaderPager extends StatefulWidget {
  const ReaderPager({
    super.key,
    required this.gallery,
    required this.images,
    required this.vertical,
    required this.rtl,
    required this.current,
    required this.onPageChanged,
    required this.tap,
    required this.gesture,
    required this.count,
    this.coverAlone = false,
    this.wide = const {},
    required this.onZoomChanged,
    this.isActive = true,
    this.move,
    this.longPages,
  });

  final NativeGallery gallery;
  final PageImageStore images;
  final bool vertical;
  final bool rtl;
  final int current;
  final ValueChanged<int> onPageChanged;
  final ReaderTap tap;

  /// A hold, double tap or two-finger tap given an action in Gestures in the Viewer.
  final ValueChanged<ViewerGesture> gesture;
  final int count;

  /// Two-page spreads with the cover by itself (`ReaderLayout.coverAlone`).
  final bool coverAlone;

  /// Wide pages, each a spread by itself (`ReaderLayout.widePages`).
  final Set<int> wide;
  final void Function(int index, bool zoomed) onZoomChanged;
  final bool isActive;

  /// Turns a spread forward (1) or back (-1) in reading order, for TalkBack's page actions.
  final ValueChanged<int>? move;

  /// Long pages register here, so taps and auto-advance scroll through them before turning (`ReaderLongPage`).
  final ReaderLongPages? longPages;

  @override
  State<ReaderPager> createState() => _ReaderPagerState();
}

class _ReaderPagerState extends State<ReaderPager> {
  late final PageController _controller = PageController(initialPage: _spread(widget.current));
  final _zoomed = <int>{};

  int _spread(int page) => ReaderLayout.spreadIndex(page, count: widget.count, coverAlone: widget.coverAlone, wide: widget.wide);
  int _startOf(int spread) => ReaderLayout.startOfSpread(spread, count: widget.count, coverAlone: widget.coverAlone, wide: widget.wide);
  int get _spreads => ReaderLayout.spreads(widget.gallery.pages.length, count: widget.count, coverAlone: widget.coverAlone, wide: widget.wide);

  /// The spread shown before the current one, to tell a step back from a step on.
  int? _cameFrom;

  @override
  void initState() {
    super.initState();
    widget.longPages?.arrivesAtEnd = _arrivesAtEnd;
  }

  /// A page laid out before the current spread is being swiped back to; the current one was reached going back
  /// when the spread after it was shown just before.
  bool _arrivesAtEnd(int index) {
    if (!mounted) return false;
    final current = ReaderLayout.start(widget.current, count: widget.count, coverAlone: widget.coverAlone, wide: widget.wide);
    final spread = ReaderLayout.start(index, count: widget.count, coverAlone: widget.coverAlone, wide: widget.wide);
    if (spread != current) return spread < current;
    final from = _cameFrom;
    return from != null && from > current;
  }

  @override
  void didUpdateWidget(ReaderPager old) {
    super.didUpdateWidget(old);
    if (old.current != widget.current) _cameFrom = ReaderLayout.start(old.current, count: widget.count, coverAlone: widget.coverAlone, wide: widget.wide);
    widget.longPages?.arrivesAtEnd = _arrivesAtEnd;
    final target = _spread(widget.current);
    if (_controller.hasClients && (_controller.page?.round() ?? target) != target) {
      _controller.jumpToPage(target);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PageView.builder(
      controller: _controller,
      scrollDirection: widget.vertical ? Axis.vertical : Axis.horizontal,
      reverse: widget.rtl && !widget.vertical,
      physics: _zoomed.isEmpty ? const PageScrollPhysics() : const NeverScrollableScrollPhysics(),
      itemCount: _spreads,
      onPageChanged: (spread) => widget.onPageChanged(_startOf(spread)),
      itemBuilder: (context, spread) => ReaderSpreadView(
        gallery: widget.gallery,
        images: widget.images,
        start: _startOf(spread),
        count: ReaderLayout.length(_startOf(spread), count: widget.count, total: widget.gallery.pages.length, coverAlone: widget.coverAlone, wide: widget.wide),
        rtl: widget.rtl,
        horizontal: !widget.vertical,
        move: widget.move,
        tap: widget.tap,
        gesture: widget.gesture,
        isActive: widget.isActive,
        longPages: widget.longPages,
        onZoomChanged: (index, zoomed) {
          setState(() => zoomed ? _zoomed.add(index) : _zoomed.remove(index));
          widget.onZoomChanged(index, zoomed);
        },
      ),
    );
  }
}

/// `ReaderContinuousView`: spreads stacked top to bottom at their natural height.
class ReaderContinuousView extends StatefulWidget {
  const ReaderContinuousView({
    super.key,
    required this.gallery,
    required this.images,
    required this.current,
    required this.onPageChanged,
    required this.tap,
    required this.gesture,
    required this.count,
    required this.rtl,
    required this.onZoomChanged,
    this.isActive = true,
    this.move,
    this.onVisibleSpreadsChanged,
    this.onCenterPageChanged,
  });

  final NativeGallery gallery;
  final PageImageStore images;
  final int current;
  final ValueChanged<int> onPageChanged;
  final ReaderTap tap;

  /// A hold, double tap or two-finger tap given an action in Gestures in the Viewer.
  final ValueChanged<ViewerGesture> gesture;
  final int count;
  final bool rtl;
  final void Function(int index, bool zoomed) onZoomChanged;
  final bool isActive;

  /// Turns a spread forward (1) or back (-1), for TalkBack's page actions.
  final ValueChanged<int>? move;
  final ValueChanged<List<int>>? onVisibleSpreadsChanged;

  /// The page at the middle of the screen once the strip rests, which Retry Translation reads.
  final ValueChanged<int>? onCenterPageChanged;

  @override
  State<ReaderContinuousView> createState() => _ReaderContinuousViewState();
}

/// The whole strip zooms as one, as on iOS: a pinch grows the pages about the fingers and pans
/// with them, a double tap zooms in on the tapped point and back out to it, and the pages under
/// the fingers stay put. The strip is laid out at the zoomed width, gaps included, so every place
/// in it scales by the same factor and its scroll offsets move in the same frame as its layout.
class _ReaderContinuousViewState extends State<ReaderContinuousView> with SingleTickerProviderStateMixin {
  static const _maximumZoom = 5.0;
  static const _doubleTapZoom = 2.5;
  static const _spacing = 4.0;

  ScrollController? _controller;
  final _horizontal = ScrollController();
  final _touches = <int, Offset>{};
  double _scale = 1;
  Size _viewport = Size.zero;

  /// While two fingers pinch: the scale they started at, their starting span, and the place in
  /// the strip (at zoom 1) that was between them.
  double? _pinchSpan;
  double _pinchScale = 1;
  Offset? _pinchAnchor;

  late final AnimationController _zoomAnimation = AnimationController(vsync: this, duration: const Duration(milliseconds: 260))
    ..addListener(_animateZoom)
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) _zoomSettled();
    });
  double _zoomFrom = 1, _zoomTo = 1;
  Offset _zoomAnchor = Offset.zero, _zoomFocal = Offset.zero;

  bool get _pinching => _pinchSpan != null;
  double get _gap => _spacing * _scale;

  /// The safe area above the first page and below the last, so the status bar or a camera cutout
  /// never covers a page's top; scaled with the strip so every place in it zooms alike.
  EdgeInsets _safe = EdgeInsets.zero;
  double get _top => _safe.top * _scale;
  double get _bottom => _safe.bottom * _scale;

  /// The place in the strip at zoom 1 under this point of the screen.
  Offset _unitPoint(Offset focal) => Offset((_horizontal.offset + focal.dx) / _scale, (_controller!.offset + focal.dy) / _scale);

  /// Lays the strip out at `next` and scrolls so `anchor` (at zoom 1) sits under `focal`.
  void _applyScale(double next, Offset anchor, Offset focal) {
    final controller = _controller;
    if (controller == null || !controller.hasClients || !_horizontal.hasClients || _viewport.isEmpty) return;
    next = next.clamp(1.0, _maximumZoom);
    final previous = _scale;
    _scale = next;
    _width = _viewport.width * next;
    _offsets = null;
    final offsets = _spreadOffsets;
    final height = math.max(0.0, offsets.last - _gap + _bottom);
    final vertical = (anchor.dy * next - focal.dy).clamp(0.0, math.max(0.0, height - _viewport.height)).toDouble();
    final horizontal = (anchor.dx * next - focal.dx).clamp(0.0, math.max(0.0, _width - _viewport.width)).toDouble();
    // Set without a scroll notification or a bounce: the new layout and the new offsets land in
    // the same frame, so nothing slides past while zooming.
    controller.position.correctPixels(vertical);
    _horizontal.position.correctPixels(horizontal);
    setState(() {});
    if ((previous > 1.01) != (next > 1.01)) widget.onZoomChanged(widget.current, next > 1.01);
  }

  void _pointerDown(PointerDownEvent event) {
    _touches[event.pointer] = event.localPosition;
    if (_touches.length != 2 || _controller?.hasClients != true || !_horizontal.hasClients) return;
    _zoomAnimation.stop();
    final first = _touches.values.first, last = _touches.values.last;
    // The list stops scrolling under a pinch; the pinch moves it instead.
    setState(() {
      _pinchScale = _scale;
      _pinchSpan = math.max(1.0, (first - last).distance);
      _pinchAnchor = _unitPoint((first + last) / 2);
    });
  }

  void _pointerMove(PointerMoveEvent event) {
    if (!_touches.containsKey(event.pointer)) return;
    _touches[event.pointer] = event.localPosition;
    final span = _pinchSpan, anchor = _pinchAnchor;
    if (_touches.length != 2 || span == null || anchor == null) return;
    final first = _touches.values.first, last = _touches.values.last;
    final distance = (first - last).distance;
    if (distance < 1) return;
    _applyScale(_pinchScale * distance / span, anchor, (first + last) / 2);
  }

  void _pointerUp(PointerEvent event) {
    _touches.remove(event.pointer);
    if (_touches.length < 2 && _pinching) {
      setState(() {
        _pinchSpan = null;
        _pinchAnchor = null;
      });
      _zoomSettled();
    }
  }

  /// A double tap on a page, at this point on the screen: the tapped point stays under the finger.
  void _toggleZoom(Offset global) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || _controller?.hasClients != true || !_horizontal.hasClients) return;
    final focal = box.globalToLocal(global);
    _zoomFrom = _scale;
    _zoomTo = _scale > 1.01 ? 1 : _doubleTapZoom;
    _zoomFocal = focal;
    _zoomAnchor = _unitPoint(focal);
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _applyScale(_zoomTo, _zoomAnchor, _zoomFocal);
      _zoomSettled();
    } else {
      _zoomAnimation.forward(from: 0);
    }
  }

  void _animateZoom() {
    final t = Curves.easeOutCubic.transform(_zoomAnimation.value);
    _applyScale(_zoomFrom + (_zoomTo - _zoomFrom) * t, _zoomAnchor, _zoomFocal);
  }

  void _zoomSettled() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    _scrolled();
    _reportVisible();
  });

  double _width = 0;
  int _reported = -1;
  int? _center;
  List<int>? _visible;
  List<double>? _offsets;

  /// Height over width of the pages shown so far, from their images.
  final _measured = <int, double>{};
  List<double>? _ratios;
  List<GalleryPage>? _ratiosPages;

  List<double> get _pageRatios {
    final pages = widget.gallery.pages;
    if (_ratios == null || !identical(_ratiosPages, pages)) {
      _ratiosPages = pages;
      _ratios = ReaderPageShape.ratios(pages, measured: _measured);
    }
    return _ratios!;
  }

  void _pageMeasured(int index, Size size) {
    final ratio = ReaderPageShape.ratio(size);
    if (ratio == null || ((_measured[index] ?? 0) - ratio).abs() <= 0.005) return;
    _measured[index] = ratio;
    _ratios = null;
    _offsets = null;
    if (mounted) setState(() {});
  }

  double _ratio(int start) {
    final ratios = _pageRatios;
    final end = math.min(ratios.length, start + widget.count);
    var ratio = ratios[start];
    for (var index = start + 1; index < end; index++) {
      ratio = math.max(ratio, ratios[index]);
    }
    return ratio;
  }

  double _height(int start) => _width / math.max(1, math.min(widget.count, widget.gallery.pages.length - start)) * _ratio(start);

  /// Where each spread starts, with one more entry past the last spread and its gap.
  List<double> get _spreadOffsets {
    if (_offsets case final offsets?) return offsets;
    var offset = _top;
    return _offsets = [offset, for (var start = 0; start < widget.gallery.pages.length; start += widget.count) offset += _height(start) + _gap];
  }

  /// Where the list scrolls to show this page just below the safe area.
  double _offset(int page) => math.max(0, _spreadOffsets[page ~/ widget.count] - _top);

  /// The first spread at or above this offset.
  int _spreadAt(double top) {
    final offsets = _spreadOffsets;
    var lower = 0;
    var upper = offsets.length - 1;
    while (lower + 1 < upper) {
      final middle = (lower + upper) ~/ 2;
      if (offsets[middle] > top + 1) {
        upper = middle;
      } else {
        lower = middle;
      }
    }
    return lower;
  }

  void _scrolled() {
    final controller = _controller;
    if (!mounted || controller == null || !controller.hasClients || !controller.position.hasViewportDimension) return;
    // The page at the top is the one reaching the safe area's top edge.
    final start = _spreadAt(controller.offset + _top) * widget.count;
    if (start != _reported && start < widget.gallery.pages.length) {
      _reported = start;
      widget.onPageChanged(start);
    }
  }

  /// Which spreads translation should read: those at least a tenth on screen, once the strip rests,
  /// so a scroll or zoom in progress does not start and stop translation.
  void _reportVisible() {
    final controller = _controller;
    if (!mounted || controller == null || !controller.hasClients || !controller.position.hasViewportDimension) return;
    final offsets = _spreadOffsets;
    final top = controller.offset;
    final bottom = top + controller.position.viewportDimension;
    // The page under the middle of the screen: in a spread, the one whose side holds it.
    final start = _spreadAt((top + bottom) / 2) * widget.count;
    final pages = math.max(1, math.min(widget.count, widget.gallery.pages.length - start));
    final left = _horizontal.hasClients ? _horizontal.offset : 0.0;
    final slot = ((left + _viewport.width / 2) / math.max(1, _width) * pages).floor().clamp(0, pages - 1);
    final center = start + (widget.rtl ? pages - 1 - slot : slot);
    if (center != _center && center < widget.gallery.pages.length) {
      _center = center;
      widget.onCenterPageChanged?.call(center);
    }
    final onVisible = widget.onVisibleSpreadsChanged;
    if (onVisible == null) return;
    final visible = <int>[];
    for (var spread = _spreadAt(top); spread + 1 < offsets.length && offsets[spread] < bottom; spread++) {
      final end = offsets[spread + 1] - _gap;
      final overlap = math.min(end, bottom) - math.max(offsets[spread], top);
      if (overlap >= (end - offsets[spread]) * 0.1) visible.add(spread * widget.count);
    }
    if (_visible == null || !listEquals(_visible, visible)) {
      _visible = visible;
      onVisible(visible);
    }
  }

  /// A page chosen outside the list (continuing where you left off, a preview, Go to Page)
  /// scrolls to it, as the native view's scroll position follows `current`.
  @override
  void didUpdateWidget(ReaderContinuousView old) {
    super.didUpdateWidget(old);
    if (!identical(old.gallery.pages, widget.gallery.pages) || old.count != widget.count) _offsets = null;
    final controller = _controller;
    if (controller == null || widget.current == _reported) return;
    _reported = widget.current;
    if (!controller.hasClients) return;
    final position = controller.position;
    controller.jumpTo(math.min(_offset(widget.current), position.hasContentDimensions ? position.maxScrollExtent : double.infinity));
  }

  @override
  void dispose() {
    _zoomAnimation.dispose();
    _controller?.dispose();
    _horizontal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (_viewport != constraints.biggest) {
          // A new width, such as after rotating, keeps the zoom and its place in the strip.
          _viewport = constraints.biggest;
        }
        final safe = MediaQuery.paddingOf(context);
        if (_safe.top != safe.top || _safe.bottom != safe.bottom) {
          _safe = EdgeInsets.only(top: safe.top, bottom: safe.bottom);
          _offsets = null;
        }
        final width = constraints.maxWidth * _scale;
        if (_width != width) {
          _width = width;
          _offsets = null;
        }
        if (_controller == null) {
          _reported = widget.current;
          _controller = ScrollController(initialScrollOffset: _offset(widget.current))..addListener(_scrolled);
          WidgetsBinding.instance.addPostFrameCallback((_) => _reportVisible());
        }
        final spreads = (widget.gallery.pages.length + widget.count - 1) ~/ widget.count;
        final physics = _pinching ? const NeverScrollableScrollPhysics() : null;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _pointerDown,
          onPointerMove: _pointerMove,
          onPointerUp: _pointerUp,
          onPointerCancel: _pointerUp,
          child: NotificationListener<ScrollEndNotification>(
            // A jump made while building (a page chosen outside the list) ends a scroll too;
            // its report waits for the frame, as it changes the reader's state.
            onNotification: (_) {
              if (!_pinching && !_zoomAnimation.isAnimating) WidgetsBinding.instance.addPostFrameCallback((_) => _reportVisible());
              return false;
            },
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              controller: _horizontal,
              physics: _scale > 1.01 ? physics : const NeverScrollableScrollPhysics(),
              child: SizedBox(
                width: width,
                height: constraints.maxHeight,
                child: ListView.separated(
                  controller: _controller,
                  padding: EdgeInsets.only(top: _top, bottom: _bottom),
                  physics: physics,
                  itemCount: spreads,
                  separatorBuilder: (_, _) => SizedBox(height: _gap),
                  itemBuilder: (context, spread) => SizedBox(
                    height: _height(spread * widget.count),
                    child: ReaderSpreadView(
                      gallery: widget.gallery,
                      images: widget.images,
                      start: spread * widget.count,
                      count: widget.count,
                      rtl: widget.rtl,
                      move: widget.move,
                      tap: widget.tap,
                      gesture: widget.gesture,
                      isActive: widget.isActive,
                      onZoomChanged: widget.onZoomChanged,
                      onMeasured: _pageMeasured,
                      sharedZoom: _toggleZoom,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// `ReaderSpreadView`: up to four pages side by side, 2 pt apart, reversed when reading right to left.
class ReaderSpreadView extends StatelessWidget {
  const ReaderSpreadView({
    super.key,
    required this.gallery,
    required this.images,
    required this.start,
    required this.count,
    required this.rtl,
    required this.tap,
    required this.gesture,
    required this.onZoomChanged,
    this.isActive = true,
    this.horizontal = false,
    this.move,
    this.onMeasured,
    this.sharedZoom,
    this.longPages,
  });

  /// The paged modes' long pages (`ReaderLongPage`); null keeps every page fitted.
  final ReaderLongPages? longPages;

  /// A page's image size once it shows, preview or full page, by page index.
  final void Function(int index, Size size)? onMeasured;
  final ValueChanged<Offset>? sharedZoom;

  final NativeGallery gallery;
  final PageImageStore images;
  final int start;
  final int count;
  final bool rtl;

  /// Pages turn sideways, so TalkBack's scroll left and right turn them too.
  final bool horizontal;

  /// Turns a spread forward (1) or back (-1) in reading order.
  final ValueChanged<int>? move;
  final ReaderTap tap;

  /// A hold, double tap or two-finger tap given an action in Gestures in the Viewer.
  final ValueChanged<ViewerGesture> gesture;
  final void Function(int index, bool zoomed) onZoomChanged;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    final indices = [for (var index = start; index < math.min(gallery.pages.length, start + count); index++) index];
    final ordered = rtl ? indices.reversed.toList() : indices;
    return ColoredBox(
      color: const Color(0xFF000000),
      child: Row(
        children: [
          for (final (slotIndex, index) in ordered.indexed) ...[
            if (slotIndex > 0) const SizedBox(width: 2),
            Expanded(
              child: ReaderPageSemantics(
                index: index,
                total: gallery.pages.length,
                rtl: rtl,
                horizontal: horizontal,
                move: move,
                child: ReaderPageView(
                  key: ValueKey(gallery.pages[index].hash),
                  index: index,
                  page: gallery.pages[index],
                  galleryID: gallery.id,
                  images: images,
                  isActive: isActive,
                  tap: (x) => tap((slotIndex + x) / ordered.length),
                  gesture: gesture,
                  sharedZoom: sharedZoom,
                  longPages: longPages,
                  rtl: rtl,
                  onZoomChanged: (zoomed) => onZoomChanged(index, zoomed),
                  onMeasured: onMeasured == null ? null : (size) => onMeasured!(index, size),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// What TalkBack reads and offers on a page: "Page N of M", Next Page and Previous Page, and, where pages turn sideways,
/// scroll left and right in the reading direction.
class ReaderPageSemantics extends StatelessWidget {
  const ReaderPageSemantics({super.key, required this.index, required this.total, required this.child, this.rtl = false, this.horizontal = false, this.move});
  final int index;
  final int total;
  final bool rtl;
  final bool horizontal;
  final ValueChanged<int>? move;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final move = this.move;
    final hasNext = index < total - 1, hasPrevious = index > 0;
    // Scrolling left shows what lies to the right: the next page when reading left to right, the one before when right to left.
    final towardRight = rtl ? -1 : 1;
    return Semantics(
      image: true,
      label: L10n.text('Page %@ of %@', ['${index + 1}', '$total']),
      customSemanticsActions: move == null
          ? null
          : {
              if (hasNext) CustomSemanticsAction(label: L10n.text('Next Page')): () => move(1),
              if (hasPrevious) CustomSemanticsAction(label: L10n.text('Previous Page')): () => move(-1),
            },
      onScrollLeft: move == null || !horizontal || !(towardRight > 0 ? hasNext : hasPrevious) ? null : () => move(towardRight),
      onScrollRight: move == null || !horizontal || !(towardRight > 0 ? hasPrevious : hasNext) ? null : () => move(-towardRight),
      child: child,
    );
  }
}

/// One page: the thumbnail while the full page loads, then a zoomable image.
class ReaderPageView extends StatefulWidget {
  const ReaderPageView({
    super.key,
    this.index = 0,
    required this.page,
    required this.galleryID,
    required this.images,
    required this.tap,
    required this.gesture,
    required this.onZoomChanged,
    this.isActive = true,
    this.onMeasured,
    this.sharedZoom,
    this.longPages,
    this.rtl = false,
  });

  /// The size of the image shown, preview or full page, whenever it changes.
  final ValueChanged<Size>? onMeasured;
  final ValueChanged<Offset>? sharedZoom;

  /// In the paged modes: a long page is shown at a readable size and scrolled through.
  final ReaderLongPages? longPages;
  final bool rtl;

  /// Where the page sits in the work, for the lines AI translation reads on from.
  final int index;
  final GalleryPage page;
  final int galleryID;
  final PageImageStore images;
  final ReaderTap tap;

  /// A hold, double tap or two-finger tap given an action in Gestures in the Viewer.
  final ValueChanged<ViewerGesture> gesture;
  final ValueChanged<bool> onZoomChanged;
  final bool isActive;

  @override
  State<ReaderPageView> createState() => _ReaderPageViewState();
}

class _ReaderPageViewState extends State<ReaderPageView> {
  ReaderPageImage? _shown;
  String? _error;

  /// Counts loads, so a load overtaken by a newer one (Censor switched meanwhile) leaves the page alone.
  int _attempt = 0;

  static CensorSettings? get _censor {
    final state = CensorState.shared;
    return state != null && state.enabled ? state.settings : null;
  }

  /// Censor's key for this page while Censor is on: the page shown must have been covered under it.
  String? get _censorKey {
    final censor = _censor;
    return censor == null ? null : PageImageStore.censorKey(hash: widget.page.hash, galleryID: widget.galleryID, settings: censor);
  }

  @override
  void initState() {
    super.initState();
    _shown = ReaderPageImage.cached(widget.page.hash, widget.images, galleryID: widget.galleryID, censor: _censor);
    _reportSize();
    CensorState.shared?.addListener(_censorChanged);
    CensorModelStore.shared?.addListener(_censorChanged);
    _load();
  }

  @override
  void dispose() {
    CensorState.shared?.removeListener(_censorChanged);
    CensorModelStore.shared?.removeListener(_censorChanged);
    super.dispose();
  }

  /// Censor turned on or off, or its recipe or models changed: the page is shown again under the new settings, veiled until
  /// it is covered.
  void _censorChanged() {
    if (!mounted || _shown?.censor == _censorKey) return;
    _attempt++;
    setState(() {
      _shown = ReaderPageImage.cached(widget.page.hash, widget.images, galleryID: widget.galleryID, censor: _censor);
      _error = null;
    });
    _reportSize();
    _load();
  }

  /// Reported after the frame: the list sizing this page rebuilds itself in response.
  void _reportSize() {
    final shown = _shown, report = widget.onMeasured;
    if (shown == null || report == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_shown, shown)) report(shown.size);
    });
  }

  @override
  void didUpdateWidget(ReaderPageView old) {
    super.didUpdateWidget(old);
    if (widget.isActive && !old.isActive) _load();
  }

  void _show(ReaderPageImage shown) {
    setState(() => _shown = shown);
    _reportSize();
  }

  Future<void> _load() async {
    final censorKey = _censorKey, censor = _censor;
    if (!widget.isActive || (_shown?.satisfies(widget.page.hash, censor: censorKey) ?? false)) return;
    final attempt = ++_attempt;
    setState(() => _error = null);
    try {
      final image = await widget.images.load(widget.page, galleryID: widget.galleryID);
      if (!mounted || attempt != _attempt) return;
      if (censor == null || censorKey == null) return _show(ReaderPageImage(hash: widget.page.hash, image: image, fullResolution: true));
      // Censor on: a strong blur while the page is checked, then the covered page. A failed check stays blurred.
      if (_shown?.censor != censorKey || !(_shown?.veiled ?? false)) {
        _show(ReaderPageImage.veiled(widget.page.hash, image, censor: censorKey, images: widget.images));
      }
      final covered = await widget.images.censored(widget.page, galleryID: widget.galleryID, settings: censor);
      if (!mounted || attempt != _attempt) return;
      _show(ReaderPageImage(hash: widget.page.hash, image: covered, fullResolution: true, censor: censorKey));
    } on Object catch (error) {
      if (mounted && attempt == _attempt) setState(() => _error = error is CensorError ? error.description : ContentError.message(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    var shown = _shown;
    // With Censor on, only a page covered (or veiled) under its settings shows.
    if (shown != null && _censorKey != null && shown.censor == null) shown = null;
    if (shown == null) {
      return LayoutBuilder(
        builder: (context, constraints) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => widget.tap(details.localPosition.dx / math.max(1, constraints.maxWidth)),
          child: Center(
            child: _error == null ? const CupertinoActivityIndicator(color: Color(0xFFFFFFFF)) : _PageError(message: _error!, retry: _load, prominent: true),
          ),
        ),
      );
    }
    return Stack(
      children: [
        Positioned.fill(
          child: shown.veiled
              ? _VeiledPage(page: shown, tap: widget.tap)
              : ZoomablePageView(
                  image: shown.image,
                  pageKey: '${widget.page.hash}:${widget.index}',
                  sharedZoom: widget.sharedZoom,
                  longPages: widget.sharedZoom == null ? widget.longPages : null,
                  index: widget.index,
                  rtl: widget.rtl,
                  tap: widget.tap,
                  gesture: widget.gesture,
                  onZoomChanged: widget.onZoomChanged,
                  translation: ReaderTranslationScope.of(context)?.balloons(widget.page.hash) ?? const [],
                  translationProgress: ReaderTranslationScope.of(context)?.progress(widget.page.hash),
                ),
        ),
        if (shown.veiled && _error == null)
          const Positioned.fill(
            child: Center(child: CupertinoActivityIndicator(color: Color(0xFFFFFFFF))),
          ),
        if (_error != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: 12,
            child: Center(
              child: _PageError(message: _error!, retry: _load),
            ),
          ),
      ],
    );
  }
}

/// A page while Censor checks it, or when it cannot: only a strong blur of its colors, fitted where the page will be.
class _VeiledPage extends StatelessWidget {
  const _VeiledPage({required this.page, required this.tap});
  final ReaderPageImage page;
  final ReaderTap tap;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final size = constraints.biggest;
      final fitted = applyBoxFit(BoxFit.contain, page.size, size).destination;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) => tap(details.localPosition.dx / math.max(1, size.width)),
        child: Stack(
          children: [
            Positioned.fromRect(
              rect: Alignment.center.inscribe(fitted, Offset.zero & size),
              child: ClipRect(
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24, tileMode: TileMode.clamp),
                  child: RawImage(image: page.image, fit: BoxFit.fill, filterQuality: ui.FilterQuality.medium),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _PageError extends StatelessWidget {
  const _PageError({required this.message, required this.retry, this.prominent = false});
  final String message;
  final VoidCallback retry;
  final bool prominent;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: retry,
    child: Container(
      padding: const EdgeInsets.all(10),
      decoration: const ShapeDecoration(color: Color(0xBF000000), shape: StadiumBorder()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(CupertinoIcons.arrow_clockwise, size: 13, color: Color(0xFFFFFFFF)),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              message,
              style: TextStyle(fontSize: prominent ? 15 : 12, color: const Color(0xFFFFFFFF)),
            ),
          ),
        ],
      ),
    ),
  );
}

/// `ZoomablePageView`: the page fitted to the screen, pinch or double tap to zoom up to 5×.
/// A single tap reports where it landed (the center while zoomed); a hold, double tap or
/// two-finger tap does what Gestures in the Viewer says.
class ZoomablePageView extends StatefulWidget {
  const ZoomablePageView({
    super.key,
    required this.image,
    required this.tap,
    required this.gesture,
    required this.onZoomChanged,
    this.translation = const [],
    this.translationProgress,
    this.pageKey,
    this.sharedZoom,
    this.longPages,
    this.index = 0,
    this.rtl = false,
  });
  final ui.Image image;

  /// Set in the paged modes, where a long page scrolls (`ReaderLongPage`); null shows every page fitted.
  final ReaderLongPages? longPages;
  final int index;
  final bool rtl;
  final String? pageKey;
  final ValueChanged<Offset>? sharedZoom;

  /// The part of the page on screen once a zoom or a move settles, when zoomed in far enough for
  /// a closer reading; normalized to the image with a top-left origin.

  /// Translated balloons laid over the page, zooming and panning with it.
  final List<TranslatedRegion> translation;

  /// The page's AI translation on its way (the skeleton), null when none is.
  final ReaderTranslationProgress? translationProgress;
  final ReaderTap tap;

  /// A hold, double tap or two-finger tap given an action in Gestures in the Viewer.
  final ValueChanged<ViewerGesture> gesture;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<ZoomablePageView> createState() => _ZoomablePageViewState();
}

class _ZoomablePageViewState extends State<ZoomablePageView> with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final AnimationController _animation = AnimationController(vsync: this, duration: const Duration(milliseconds: 280));
  Animation<Matrix4>? _zoom;
  Offset? _doubleTapPosition;
  Offset? _doubleTapGlobal;
  bool _zoomed = false;

  /// Read on every build, so a change in the viewer settings reaches pages already open.
  ViewerAction _action(ViewerGesture gesture) => gesture.action();

  @override
  void initState() {
    super.initState();
    ViewerGesture.changes.addListener(_gesturesChanged);
    _transform.addListener(_reportZoom);
    _animation.addListener(() {
      if (_zoom != null) _transform.value = _zoom!.value;
    });
  }

  @override
  void dispose() {
    ViewerGesture.changes.removeListener(_gesturesChanged);
    if (_zoomed) widget.onZoomChanged(false);
    _transform.dispose();
    _animation.dispose();
    super.dispose();
  }

  void _gesturesChanged() {
    if (mounted) setState(() {});
  }

  double get _scale => _transform.value.getMaxScaleOnAxis();

  void _reportZoom() {
    final zoomed = _scale > 1.01;
    if (zoomed != _zoomed) {
      _zoomed = zoomed;
      widget.onZoomChanged(zoomed);
      setState(() {});
    }
  }

  void _animateTo(Matrix4 target) {
    _zoom = Matrix4Tween(begin: _transform.value, end: target).animate(CurvedAnimation(parent: _animation, curve: Curves.easeOutCubic));
    _animation.forward(from: 0);
  }

  void _doubleTap(Size size) {
    if (_action(ViewerGesture.doubleTap) != ViewerAction.zoom) return widget.gesture(ViewerGesture.doubleTap);
    if (widget.sharedZoom case final shared?) return shared(_doubleTapGlobal ?? Offset.zero);
    if (_scale > 1.1) return _animateTo(Matrix4.identity());
    // Zoom to a rectangle 1/2.5 of the viewport around the tapped point.
    final point = _doubleTapPosition ?? size.center(Offset.zero);
    const scale = 2.5;
    final x = -point.dx * (scale - 1);
    final y = -point.dy * (scale - 1);
    _animateTo(
      Matrix4.identity()
        ..translateByDouble(x.clamp(-size.width * (scale - 1), 0), y.clamp(-size.height * (scale - 1), 0), 0, 1)
        ..scaleByDouble(scale, scale, 1, 1),
    );
  }

  /// A long page at its readable size, scrolled along its length at zoom 1; zoomed in, the part on screen
  /// zooms and pans as any page does. Translated balloons are drawn in the page and move with it.
  Widget _longPage(ReaderLongPageAxis axis, ReaderLongPages pages, Size image, Size viewport) {
    final content = ReaderLongPage.size(image, viewport, axis);
    return ReaderLongPageScroller(
      axis: axis,
      content: content,
      viewport: viewport,
      rtl: widget.rtl,
      atEnd: pages.arrivesAtEnd(widget.index),
      enabled: !_zoomed,
      pages: pages,
      index: widget.index,
      child: Stack(
        fit: StackFit.expand,
        children: [
          TranslationViewportProbe(
            imageKey: widget.pageKey,
            child: RawImage(image: widget.image, fit: BoxFit.fill, filterQuality: ui.FilterQuality.medium),
          ),
          // Always there, so a skeleton can fade out after a failure and the translation fade in over it.
          ReaderTranslationOverlay(
            regions: widget.translation,
            style: ReaderTranslationScope.of(context)?.style ?? const TranslationStyle(),
            progress: widget.translationProgress,
          ),
        ],
      ),
    );
  }

  /// Where the fitted page sits inside the view.
  Rect _imageRect(Size size) {
    final fitted = applyBoxFit(BoxFit.contain, Size(widget.image.width.toDouble(), widget.image.height.toDouble()), size).destination;
    return Alignment.center.inscribe(fitted, Offset.zero & size);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        final doubleTaps = _action(ViewerGesture.doubleTap) != ViewerAction.none;
        final imageSize = Size(widget.image.width.toDouble(), widget.image.height.toDouble());
        final longPages = widget.longPages;
        final longAxis = longPages == null || widget.sharedZoom != null ? null : ReaderLongPage.axis(imageSize, size);
        final page = longAxis != null && longPages != null
            ? _longPage(longAxis, longPages, imageSize, size)
            : SizedBox.fromSize(
                size: size,
                child: Stack(
                  children: [
                    Positioned.fromRect(
                      rect: _imageRect(size),
                      child: TranslationViewportProbe(
                        imageKey: widget.pageKey,
                        child: RawImage(image: widget.image, fit: BoxFit.fill, filterQuality: ui.FilterQuality.medium),
                      ),
                    ),
                    Positioned.fromRect(
                      rect: _imageRect(size),
                      child: ReaderTranslationOverlay(
                        regions: widget.translation,
                        style: ReaderTranslationScope.of(context)?.style ?? const TranslationStyle(),
                        progress: widget.translationProgress,
                      ),
                    ),
                  ],
                ),
              );
        final viewer = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => widget.tap(_zoomed ? 0.5 : details.localPosition.dx / math.max(1, size.width)),
          // Without a double tap action, quick taps on the sides only turn pages, and a tap no
          // longer waits to see whether a second one follows.
          onDoubleTapDown: doubleTaps
              ? (details) {
                  _doubleTapPosition = details.localPosition;
                  _doubleTapGlobal = details.globalPosition;
                }
              : null,
          onDoubleTap: doubleTaps ? () => _doubleTap(size) : null,
          onLongPress: _action(ViewerGesture.hold) == ViewerAction.none ? null : () => widget.gesture(ViewerGesture.hold),
          child: widget.sharedZoom != null
              ? page
              : InteractiveViewer(
                  transformationController: _transform,
                  minScale: 1,
                  maxScale: 5,
                  panEnabled: _zoomed,
                  boundaryMargin: _zoomed ? EdgeInsets.symmetric(horizontal: size.width / 2, vertical: size.height / 2) : EdgeInsets.zero,
                  child: page,
                ),
        );
        final actions = ViewerGesture.customActions();
        return Semantics(
          customSemanticsActions: {for (final (gesture, action) in actions) CustomSemanticsAction(label: action.title): () => widget.gesture(gesture)},
          child: ViewerTwoFingerTap(
            enabled: _action(ViewerGesture.twoFingerTap) != ViewerAction.none,
            onTap: () => widget.gesture(ViewerGesture.twoFingerTap),
            child: viewer,
          ),
        );
      },
    );
  }
}

/// Two fingers set down and lifted together, quickly and without moving: a tap, not a pinch.
/// It listens beside the page's own gestures and never takes a touch from them.
class ViewerTwoFingerTap extends StatefulWidget {
  const ViewerTwoFingerTap({super.key, required this.enabled, required this.onTap, required this.child});
  final bool enabled;
  final VoidCallback onTap;
  final Widget child;

  /// Longer, or moved farther, is a pinch or a pan.
  static const maxDuration = Duration(milliseconds: 350);
  static const slop = 18.0;

  @override
  State<ViewerTwoFingerTap> createState() => _ViewerTwoFingerTapState();
}

class _ViewerTwoFingerTapState extends State<ViewerTwoFingerTap> {
  final _down = <int, Offset>{};
  int _most = 0;
  bool _moved = false;
  DateTime? _start;

  void _reset() {
    _most = 0;
    _moved = false;
    _start = null;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        if (_down.isEmpty) {
          _reset();
          _start = DateTime.now();
        }
        _down[event.pointer] = event.localPosition;
        _most = math.max(_most, _down.length);
      },
      onPointerMove: (event) {
        final from = _down[event.pointer];
        if (from != null && (event.localPosition - from).distance > ViewerTwoFingerTap.slop) _moved = true;
      },
      onPointerUp: (event) {
        _down.remove(event.pointer);
        if (_down.isNotEmpty) return;
        final start = _start;
        if (_most == 2 && !_moved && start != null && DateTime.now().difference(start) <= ViewerTwoFingerTap.maxDuration) widget.onTap();
        _reset();
      },
      onPointerCancel: (event) {
        _down.remove(event.pointer);
        _moved = true;
      },
      child: widget.child,
    );
  }
}
