import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';

/// An activity indicator that turns only while it is drawn.
///
/// A list keeps the row under its last one built, and the app keeps every mode's lists alive behind the one
/// on screen. A plain indicator there keeps its ticker going, and each tick has the whole screen drawn again:
/// 120 frames a second of a picture that does not change, the glass over it blurred anew each time. This one
/// rests as soon as a tick passes without it being painted, and turns again with the first paint.
class OnScreenSpinner extends StatefulWidget {
  const OnScreenSpinner({super.key, this.radius = 10, this.color});

  final double radius;
  final Color? color;

  @override
  State<OnScreenSpinner> createState() => _OnScreenSpinnerState();
}

class _OnScreenSpinnerState extends State<OnScreenSpinner> {
  static const _watch = Duration(milliseconds: 400);

  bool _turning = false;
  bool _painted = false;
  bool _waking = false;
  Timer? _timer;

  void _onPaint() {
    _painted = true;
    if (_turning || _waking) return;
    // Painting is no time to rebuild: the turn starts with the next frame.
    _waking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _waking = false;
      if (!mounted || _turning) return;
      setState(() => _turning = true);
      _timer = Timer.periodic(_watch, (_) => _check());
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Turning, it is painted every frame; a whole watch without a paint means nothing shows it.
  void _check() {
    if (_painted) {
      _painted = false;
      return;
    }
    _timer?.cancel();
    _timer = null;
    if (mounted) setState(() => _turning = false);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _PaintSignal(
    onPaint: _onPaint,
    child: CupertinoActivityIndicator(radius: widget.radius, color: widget.color, animating: _turning),
  );
}

class _PaintSignal extends SingleChildRenderObjectWidget {
  const _PaintSignal({required this.onPaint, required super.child});

  final VoidCallback onPaint;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPaintSignal(onPaint);

  @override
  void updateRenderObject(BuildContext context, _RenderPaintSignal renderObject) => renderObject.onPaint = onPaint;
}

class _RenderPaintSignal extends RenderProxyBox {
  _RenderPaintSignal(this.onPaint);

  VoidCallback onPaint;

  @override
  void paint(PaintingContext context, Offset offset) {
    onPaint();
    super.paint(context, offset);
  }
}
