import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';

import 'reader_models.dart';

/// What a long page on screen answers to (iOS `PageScrollView.stepWithin`).
abstract interface class ReaderLongPageHandle {
  /// Moves a screen through the page in reading order (1 on, -1 back); false at its end, when the page turns.
  bool step(int delta);

  /// Whether a vertical swipe starting at [globalPosition] is the page's to move: it lies on a tall page that
  /// can still move that way ([down]: the finger moving down, showing more above).
  bool holdsSwipe(Offset globalPosition, {required bool down});
}

/// The long pages laid out in a paged viewer (iOS `ReaderPageSteps`), so a tap on the side or auto-advance
/// first moves through the one on screen, and the viewer's own vertical swipes (pull down to close, swipe up
/// for information) leave alone a tall page that can still move.
class ReaderLongPages {
  final _pages = <int, ReaderLongPageHandle>{};

  /// Whether a page is being reached going back, so a long one opens at its end. Set by the pager.
  bool Function(int index) arrivesAtEnd = _never;
  static bool _never(int index) => false;

  void register(int index, ReaderLongPageHandle page) => _pages[index] = page;
  void unregister(int index, ReaderLongPageHandle page) {
    if (identical(_pages[index], page)) _pages.remove(index);
  }

  /// Moves a screen through a long page of the spread starting at [start], in reading order. False when none
  /// of its pages can move that way: the page turns.
  bool step(int delta, {required int start, required int count}) {
    final pages = [for (var index = start; index < start + ReaderLayout.count(count); index++) index];
    for (final index in delta > 0 ? pages : pages.reversed) {
      if (_pages[index]?.step(delta) ?? false) return true;
    }
    return false;
  }

  bool holdsSwipe(Offset globalPosition, {required bool down}) => _pages.values.any((page) => page.holdsSwipe(globalPosition, down: down));
}

/// A long page shown at a readable size ([ReaderLongPage.size]) in a place of [viewport]'s size, scrolled
/// along [axis] by one finger. A drag across it, or one past the end it has reached, is not taken, so the
/// pager turns the page (as at the end of a zoomed page) and the viewer's swipes work; pinches are left to the
/// zoom around it. [child] is the page at [content]'s size; overlays drawn in it move with the page.
class ReaderLongPageScroller extends StatefulWidget {
  const ReaderLongPageScroller({
    super.key,
    required this.axis,
    required this.content,
    required this.viewport,
    required this.child,
    this.rtl = false,
    this.atEnd = false,
    this.enabled = true,
    this.pages,
    this.index = 0,
    this.onDragStart,
  });

  final ReaderLongPageAxis axis;
  final Size content;
  final Size viewport;
  final Widget child;

  /// Read right to left: a wide page opens at its right end and reads leftwards.
  final bool rtl;

  /// Reached going back: it opens at its end. Read when the page is first laid out.
  final bool atEnd;

  /// Off while the page is zoomed, when the zoom around it pans.
  final bool enabled;
  final ReaderLongPages? pages;
  final int index;
  final VoidCallback? onDragStart;

  @override
  State<ReaderLongPageScroller> createState() => _ReaderLongPageScrollerState();
}

class _ReaderLongPageScrollerState extends State<ReaderLongPageScroller> with SingleTickerProviderStateMixin implements ReaderLongPageHandle {
  /// How far into the page the screen is along its axis, from 0 to [_extent].
  final _offset = ValueNotifier<double>(0);
  late final AnimationController _motion = AnimationController.unbounded(vsync: this)..addListener(_moved);

  bool get _vertical => widget.axis == ReaderLongPageAxis.vertical;
  double get _length => _vertical ? widget.viewport.height : widget.viewport.width;
  double get _extent => math.max(0, (_vertical ? widget.content.height : widget.content.width) - _length);

  @override
  void initState() {
    super.initState();
    _offset.value = ReaderLongPage.start(widget.axis, rtl: widget.rtl, atEnd: widget.atEnd, extent: _extent);
    widget.pages?.register(widget.index, this);
  }

  @override
  void didUpdateWidget(ReaderLongPageScroller old) {
    super.didUpdateWidget(old);
    if (old.pages != widget.pages || old.index != widget.index) {
      old.pages?.unregister(old.index, this);
      widget.pages?.register(widget.index, this);
    }
    // A new shape, such as after rotating, opens the page again at its start.
    if (old.axis != widget.axis || old.content != widget.content || old.viewport != widget.viewport || old.rtl != widget.rtl) {
      _motion.stop();
      _offset.value = ReaderLongPage.start(widget.axis, rtl: widget.rtl, atEnd: widget.atEnd, extent: _extent);
    }
    if (!widget.enabled) _motion.stop();
  }

  @override
  void dispose() {
    widget.pages?.unregister(widget.index, this);
    _motion.dispose();
    _offset.dispose();
    super.dispose();
  }

  void _moved() => _set(_motion.value, fromMotion: true);

  void _set(double value, {bool fromMotion = false}) {
    final clamped = value.clamp(0.0, _extent).toDouble();
    _offset.value = clamped;
    // A fling stops at the page's ends rather than running on into nothing.
    if (fromMotion && clamped != value && _motion.isAnimating) _motion.stop();
  }

  double _along(Offset value) => _vertical ? value.dy : value.dx;

  bool _allows(Offset movement) => widget.enabled && ReaderLongPage.pansWithin(widget.axis, movement, _offset.value, _extent);

  void _dragStart() {
    _motion.stop();
    widget.onDragStart?.call();
  }

  void _dragUpdate(Offset delta) => _set(_offset.value - _along(delta));

  void _dragEnd(Offset velocity) {
    final speed = -_along(velocity);
    if (speed.abs() < 50) return;
    _motion.value = _offset.value;
    _motion.animateWith(ClampingScrollSimulation(position: _offset.value, velocity: speed));
  }

  @override
  bool step(int delta) {
    if (!widget.enabled || !mounted) return false;
    final target = ReaderLongPage.step(delta, widget.axis, rtl: widget.rtl, offset: _offset.value, extent: _extent, length: _length);
    if (target == null) return false;
    _motion.value = _offset.value;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduceMotion) {
      _motion.stop();
      _set(target);
    } else {
      _motion.animateTo(target, duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic);
    }
    return true;
  }

  @override
  bool holdsSwipe(Offset globalPosition, {required bool down}) {
    if (!_vertical || !widget.enabled || !mounted) return false;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize || !(Offset.zero & box.size).contains(box.globalToLocal(globalPosition))) return false;
    return down ? _offset.value > 0.5 : _offset.value < _extent - 0.5;
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.content, viewport = widget.viewport;
    return SizedBox.fromSize(
      size: viewport,
      child: ClipRect(
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            ReaderLongPageDragRecognizer: GestureRecognizerFactoryWithHandlers<ReaderLongPageDragRecognizer>(
              () => ReaderLongPageDragRecognizer(axis: widget.axis, allows: _allows),
              (recognizer) => recognizer
                ..axis = widget.axis
                ..allows = _allows
                ..onStart = _dragStart
                ..onUpdate = _dragUpdate
                ..onEnd = _dragEnd,
            ),
          },
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              ValueListenableBuilder<double>(
                valueListenable: _offset,
                child: widget.child,
                builder: (context, offset, child) => Positioned(
                  left: _vertical ? (viewport.width - content.width) / 2 : -offset,
                  top: _vertical ? -offset : (viewport.height - content.height) / 2,
                  width: content.width,
                  height: content.height,
                  child: child!,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One finger moving along a long page that still has more that way. It decides as soon as the finger has
/// clearly moved: along the page with room, it takes the touch (before the pager, which waits a little
/// longer); across it, past its end, or with a second finger down (a pinch), it lets go at once.
class ReaderLongPageDragRecognizer extends OneSequenceGestureRecognizer {
  ReaderLongPageDragRecognizer({required this.axis, required this.allows, super.debugOwner});

  ReaderLongPageAxis axis;

  /// Whether a drag of this movement so far is the page's to make.
  bool Function(Offset movement) allows;
  VoidCallback? onStart;
  void Function(Offset delta)? onUpdate;
  void Function(Offset velocity)? onEnd;

  /// How far the finger moves before the drag is decided; less than the pager's touch slop.
  static const decision = 10.0;

  int? _pointer;
  Offset _start = Offset.zero;
  Offset _last = Offset.zero;
  bool _accepted = false;
  VelocityTracker? _tracker;

  @override
  bool isPointerAllowed(PointerDownEvent event) => event.kind != PointerDeviceKind.mouse || event.buttons == kPrimaryButton;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    // A second finger is a pinch: the zoom has it.
    if (_pointer != null) {
      resolve(GestureDisposition.rejected);
      return;
    }
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _start = _last = event.position;
    _accepted = false;
    _tracker = VelocityTracker.withKind(event.kind)..addPosition(event.timeStamp, event.position);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _tracker?.addPosition(event.timeStamp, event.position);
    if (event is PointerMoveEvent) {
      if (!_accepted) {
        final movement = event.position - _start;
        final along = axis == ReaderLongPageAxis.vertical ? movement.dy : movement.dx;
        final across = axis == ReaderLongPageAxis.vertical ? movement.dx : movement.dy;
        if (along.abs() > decision && along.abs() > across.abs()) {
          if (!allows(movement)) return _letGo(event.pointer);
          _accepted = true;
          _last = event.position;
          resolve(GestureDisposition.accepted);
          onStart?.call();
        } else if (across.abs() > decision) {
          return _letGo(event.pointer);
        }
        return;
      }
      onUpdate?.call(event.position - _last);
      _last = event.position;
    } else if (event is PointerUpEvent) {
      if (_accepted) onEnd?.call(_tracker?.getVelocity().pixelsPerSecond ?? Offset.zero);
      stopTrackingPointer(event.pointer);
    } else if (event is PointerCancelEvent) {
      stopTrackingPointer(event.pointer);
    }
  }

  void _letGo(int pointer) {
    resolve(GestureDisposition.rejected);
    stopTrackingPointer(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pointer = null;
    _accepted = false;
    _tracker = null;
  }

  @override
  String get debugDescription => 'long page drag';
}
