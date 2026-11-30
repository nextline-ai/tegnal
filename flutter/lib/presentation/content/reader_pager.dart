import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../../core/content/content_errors.dart';
import '../../core/content/gallery_content.dart';
import '../../core/support/l10n.dart';
import 'image_translation.dart';
import 'page_image_store.dart';
import 'reader_models.dart';
import 'reader_translation.dart';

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
    required this.onZoomChanged,
    this.isActive = true,
    this.move,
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
  final void Function(int index, bool zoomed) onZoomChanged;
  final bool isActive;

  /// Turns a spread forward (1) or back (-1) in reading order, for TalkBack's page actions.
  final ValueChanged<int>? move;

  @override
  State<ReaderPager> createState() => _ReaderPagerState();
}

class _ReaderPagerState extends State<ReaderPager> {
  late final PageController _controller = PageController(initialPage: _spread(widget.current));
  final _zoomed = <int>{};

  int _spread(int page) => page ~/ widget.count;
  int get _spreads => (widget.gallery.pages.length + widget.count - 1) ~/ widget.count;

  @override
  void didUpdateWidget(ReaderPager old) {
    super.didUpdateWidget(old);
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
      onPageChanged: (spread) => widget.onPageChanged(spread * widget.count),
      itemBuilder: (context, spread) => ReaderSpreadView(
        gallery: widget.gallery,
        images: widget.images,
        start: spread * widget.count,
        count: widget.count,
        rtl: widget.rtl,
        horizontal: !widget.vertical,
        move: widget.move,
        tap: widget.tap,
        gesture: widget.gesture,
        isActive: widget.isActive,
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

  @override
  State<ReaderContinuousView> createState() => _ReaderContinuousViewState();
}

class _ReaderContinuousViewState extends State<ReaderContinuousView> {
  ScrollController? _controller;
  final _horizontal = ScrollController();
  final _touches = <int, Offset>{};
  double _scale = 1;
  double? _pinchSpan;
  double _pinchScale = 1;

  void _setScale(double value, Offset focal) {
    final next = value.clamp(1.0, 5.0);
    if (next == _scale || _controller?.hasClients != true || !_horizontal.hasClients) return;
    final previous = _scale;
    final vertical = (_controller!.offset + focal.dy) * next / previous - focal.dy;
    final horizontal = (_horizontal.offset + focal.dx) * next / previous - focal.dx;
    setState(() => _scale = next);
    if ((previous > 1.01) != (next > 1.01)) widget.onZoomChanged(widget.current, next > 1.01);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _scale != next || _controller?.hasClients != true || !_horizontal.hasClients) return;
      _controller!.jumpTo(vertical.clamp(0.0, _controller!.position.maxScrollExtent));
      _horizontal.jumpTo(horizontal.clamp(0.0, _horizontal.position.maxScrollExtent));
    });
  }

  void _pinch(PointerMoveEvent event) {
    if (!_touches.containsKey(event.pointer)) return;
    _touches[event.pointer] = event.localPosition;
    if (_touches.length != 2) return;
    final first = _touches.values.first, last = _touches.values.last;
    final span = (first - last).distance;
    if (span < 1) return;
    _pinchSpan ??= span;
    _setScale(_pinchScale * span / _pinchSpan!, (first + last) / 2);
  }

  void _endTouch(PointerEvent event) {
    _touches.remove(event.pointer);
    _pinchSpan = null;
    _pinchScale = _scale;
  }

  double _width = 0;
  int _reported = -1;
  List<int> _visible = const [];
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

  List<double> get _spreadOffsets {
    if (_offsets case final offsets?) return offsets;
    var offset = 0.0;
    return _offsets = [0, for (var start = 0; start < widget.gallery.pages.length; start += widget.count) offset += _height(start) + 4];
  }

  double _offset(int page) => _spreadOffsets[page ~/ widget.count];

  void _scrolled() {
    final controller = _controller;
    if (!mounted || controller == null || !controller.hasClients || !controller.position.hasViewportDimension) return;
    final offsets = _spreadOffsets;
    final top = controller.offset;
    final bottom = top + controller.position.viewportDimension;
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
    final start = lower * widget.count;
    if (start != _reported && start < widget.gallery.pages.length) {
      _reported = start;
      widget.onPageChanged(start);
    }
    final onVisible = widget.onVisibleSpreadsChanged;
    if (onVisible == null) return;
    final visible = <int>[];
    for (var spread = lower; spread + 1 < offsets.length && offsets[spread] < bottom; spread++) {
      final end = offsets[spread + 1] - 4;
      final overlap = math.min(end, bottom) - math.max(offsets[spread], top);
      if (overlap >= (end - offsets[spread]) * 0.1) visible.add(spread * widget.count);
    }
    if (!listEquals(_visible, visible)) {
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
    _controller?.dispose();
    _horizontal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth * _scale;
        if (_width != width) {
          _width = width;
          _offsets = null;
        }
        if (_controller == null) {
          _reported = widget.current;
          _controller = ScrollController(initialScrollOffset: _offset(widget.current))..addListener(_scrolled);
        }
        final spreads = (widget.gallery.pages.length + widget.count - 1) ~/ widget.count;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            _touches[event.pointer] = event.localPosition;
            if (_touches.length == 2) {
              _pinchScale = _scale;
              _pinchSpan = math.max(1, (_touches.values.first - _touches.values.last).distance);
            }
          },
          onPointerMove: _pinch,
          onPointerUp: _endTouch,
          onPointerCancel: _endTouch,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            controller: _horizontal,
            child: SizedBox(
              width: width,
              height: constraints.maxHeight,
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  WidgetsBinding.instance.addPostFrameCallback((_) => _scrolled());
                  return false;
                },
                child: ListView.separated(
                  controller: _controller,
                  itemCount: spreads,
                  separatorBuilder: (_, _) => const SizedBox(height: 4),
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
                      sharedZoom: (point) {
                        final box = context.findRenderObject() as RenderBox?;
                        final focal = box?.globalToLocal(point) ?? Offset(constraints.maxWidth / 2, constraints.maxHeight / 2);
                        _setScale(_scale > 1.01 ? 1 : 2.5, focal);
                      },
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
  });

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
  });

  /// The size of the image shown, preview or full page, whenever it changes.
  final ValueChanged<Size>? onMeasured;
  final ValueChanged<Offset>? sharedZoom;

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
  ui.Image? _image;
  bool _fullResolution = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final full = widget.images.cachedImage(widget.page.hash);
    _image = full ?? widget.images.cachedImage(widget.page.hash, thumbnail: true);
    _fullResolution = full != null;
    _reportSize();
    _load();
  }

  /// Reported after the frame: the list sizing this page rebuilds itself in response.
  void _reportSize() {
    final image = _image, report = widget.onMeasured;
    if (image == null || report == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_image, image)) report(Size(image.width.toDouble(), image.height.toDouble()));
    });
  }

  @override
  void didUpdateWidget(ReaderPageView old) {
    super.didUpdateWidget(old);
    if (widget.isActive && !old.isActive) _load();
  }

  Future<void> _load() async {
    if (!widget.isActive || _fullResolution) return;
    setState(() => _error = null);
    try {
      final image = await widget.images.load(widget.page, galleryID: widget.galleryID);
      if (!mounted) return;
      setState(() {
        _image = image;
        _fullResolution = true;
      });
      _reportSize();
    } on Object catch (error) {
      if (mounted) setState(() => _error = ContentError.message(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (image == null) {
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
          child: ZoomablePageView(
            image: image,
            pageKey: '${widget.page.hash}:${widget.index}',
            sharedZoom: widget.sharedZoom,
            tap: widget.tap,
            gesture: widget.gesture,
            onZoomChanged: widget.onZoomChanged,
            translation: ReaderTranslationScope.of(context)?.balloons(widget.page.hash) ?? const [],
          ),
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
    this.pageKey,
    this.sharedZoom,
  });
  final ui.Image image;
  final String? pageKey;
  final ValueChanged<Offset>? sharedZoom;

  /// The part of the page on screen once a zoom or a move settles, when zoomed in far enough for
  /// a closer reading; normalized to the image with a top-left origin.

  /// Translated balloons laid over the page, zooming and panning with it.
  final List<TranslatedRegion> translation;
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
        final page = SizedBox.fromSize(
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
              if (widget.translation.isNotEmpty)
                Positioned.fromRect(
                  rect: _imageRect(size),
                  child: TranslatedRegionsLayer(regions: widget.translation, style: ReaderTranslationScope.of(context)?.style ?? const TranslationStyle()),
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
