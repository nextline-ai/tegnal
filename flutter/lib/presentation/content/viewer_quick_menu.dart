import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/tegnal_theme.dart';
import '../design/layout_metrics.dart';

/// The viewers' quick menu glass: the same clear glass as the Up Next bar, always dark, with the
/// device's rounded corners.
class ViewerPanelGlass extends StatelessWidget {
  const ViewerPanelGlass({super.key, required this.child, this.cornerRadius = 44});
  final Widget child;
  final double cornerRadius;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.all(Radius.circular(cornerRadius)),
      side: const BorderSide(color: Color(0x2EFFFFFF), width: 0.5),
    );
    return ClipPath(
      clipper: ShapeBorderClipper(shape: shape),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: DecoratedBox(
          decoration: ShapeDecoration(shape: shape, color: const Color(0x8C404044)),
          child: child,
        ),
      ),
    );
  }
}

/// `ViewerQuickMenuPanel`: laid out as the Camera app lays out its controls, a glass sheet inset
/// from the screen's edges with its tools as round buttons in three columns, their names
/// underneath. Pulling it down puts it away.
class ViewerQuickMenuPanel extends StatefulWidget {
  const ViewerQuickMenuPanel({super.key, required this.close, required this.navigation, required this.actions});
  final VoidCallback close;
  final Widget navigation;
  final Widget actions;

  @override
  State<ViewerQuickMenuPanel> createState() => _ViewerQuickMenuPanelState();
}

class _ViewerQuickMenuPanelState extends State<ViewerQuickMenuPanel> {
  double _pull = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onVerticalDragUpdate: (details) => setState(() => _pull = (_pull + details.delta.dy).clamp(0, 400)),
    onVerticalDragEnd: (details) {
      final close = _pull > 70 || (details.primaryVelocity ?? 0) > 700;
      setState(() => _pull = 0);
      if (close) widget.close();
    },
    child: AnimatedContainer(
      duration: _pull == 0 ? const Duration(milliseconds: 260) : Duration.zero,
      curve: Curves.easeOutCubic,
      transform: Matrix4.translationValues(0, _pull, 0),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: ReadableWidth.form.value),
        child: ViewerPanelGlass(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [widget.navigation, const SizedBox(height: 18), widget.actions]),
          ),
        ),
      ),
    ),
  );
}

const _white = Color(0xFFFFFFFF);
const _buttonFill = Color(0x1FFFFFFF);

/// One tool of the quick menu: a round button with its name underneath.
class ViewerQuickMenuButton extends StatefulWidget {
  const ViewerQuickMenuButton({super.key, required this.title, required this.icon, this.onTap, this.progress});
  final String title;
  final Widget icon;
  final VoidCallback? onTap;

  /// A download under way, 0...1: a turning ring around the circle shows how far it is.
  final double? progress;

  @override
  State<ViewerQuickMenuButton> createState() => _ViewerQuickMenuButtonState();
}

class _ViewerQuickMenuButtonState extends State<ViewerQuickMenuButton> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Semantics(
      button: true,
      label: widget.title,
      value: widget.progress == null ? null : downloadProgressValue(widget.progress!),
      enabled: enabled,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        child: Opacity(
          opacity: enabled ? 1 : 0.4,
          child: AnimatedScale(
            scale: _pressed ? 0.92 : 1,
            duration: const Duration(milliseconds: 150),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: const ShapeDecoration(color: _buttonFill, shape: CircleBorder()),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Center(child: widget.icon),
                      if (widget.progress case final progress?)
                        Padding(padding: const EdgeInsets.all(1.5), child: DownloadProgressRing(progress: progress, lineWidth: 3)),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(15, color: _white.withValues(alpha: 0.9)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A download's progress read out: the share of pages on the device as a percentage.
String downloadProgressValue(double progress) => '${(progress.clamp(0, 1) * 100).round()}%';

/// A download in progress: a ring that keeps turning, its bright arc as long as the share of pages
/// already on the device (a short arc before the first page, so it reads as working).
class DownloadProgressRing extends StatefulWidget {
  const DownloadProgressRing({super.key, required this.progress, this.lineWidth = 3});
  final double progress;
  final double lineWidth;

  @override
  State<DownloadProgressRing> createState() => _DownloadProgressRingState();
}

class _DownloadProgressRingState extends State<DownloadProgressRing> with SingleTickerProviderStateMixin {
  /// One turn every 1.4 seconds.
  late final _turn = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduce Motion holds the ring still, its arc starting at the top.
    if (MediaQuery.disableAnimationsOf(context)) {
      _turn.stop();
      _turn.value = 0;
    } else if (!_turn.isAnimating) {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: math.max(0.12, math.min(1, widget.progress))),
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
        builder: (context, trim, _) => AnimatedBuilder(
          animation: _turn,
          builder: (context, _) => CustomPaint(painter: _RingPainter(trim: trim, turn: _turn.value, lineWidth: widget.lineWidth)),
        ),
      ),
    ),
  );
}

class _RingPainter extends CustomPainter {
  const _RingPainter({required this.trim, required this.turn, required this.lineWidth});
  final double trim;
  final double turn;
  final double lineWidth;

  @override
  void paint(Canvas canvas, Size size) {
    // Stroked on the circle's edge, half inside and half outside, as SwiftUI strokes a shape.
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: math.min(size.width, size.height) / 2);
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = lineWidth
      ..color = _white.withValues(alpha: 0.2);
    canvas.drawOval(rect, track);
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = lineWidth
      ..strokeCap = StrokeCap.round
      ..color = _white;
    canvas.drawArc(rect, (turn - 0.25) * 2 * math.pi, trim * 2 * math.pi, false, arc);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.trim != trim || old.turn != turn || old.lineWidth != lineWidth;
}

/// A round glass control in the quick menu's top row.
class ViewerQuickMenuCircle extends StatelessWidget {
  const ViewerQuickMenuCircle({super.key, required this.icon, required this.label, this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    enabled: onTap != null,
    excludeSemantics: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: const ShapeDecoration(color: _buttonFill, shape: CircleBorder()),
        child: Icon(icon, size: 19, color: onTap == null ? _white.withValues(alpha: 0.3) : _white),
      ),
    ),
  );
}

/// The page position between the arrows: a capsule that opens the page jump.
class ViewerQuickMenuPosition extends StatelessWidget {
  const ViewerQuickMenuPosition({super.key, required this.text, this.onTap});
  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      height: 44,
      decoration: const ShapeDecoration(color: _buttonFill, shape: StadiumBorder()),
      alignment: Alignment.center,
      child: Text(
        text,
        style: TegnalType.style(17, weight: FontWeight.w600, color: _white),
      ),
    ),
  );
}

/// The quick menu's top row: previous, the position, next and close.
class ViewerQuickMenuNavigation extends StatelessWidget {
  const ViewerQuickMenuNavigation({
    super.key,
    required this.position,
    required this.previousLabel,
    required this.nextLabel,
    required this.closeLabel,
    this.previous,
    this.next,
    this.jump,
    required this.close,
  });
  final String position;
  final String previousLabel;
  final String nextLabel;
  final String closeLabel;
  final VoidCallback? previous;
  final VoidCallback? next;
  final VoidCallback? jump;
  final VoidCallback close;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      ViewerQuickMenuCircle(icon: CupertinoIcons.chevron_left, label: previousLabel, onTap: previous),
      const SizedBox(width: 12),
      Expanded(
        child: ViewerQuickMenuPosition(text: position, onTap: jump),
      ),
      const SizedBox(width: 12),
      ViewerQuickMenuCircle(icon: CupertinoIcons.chevron_right, label: nextLabel, onTap: next),
      const SizedBox(width: 12),
      ViewerQuickMenuCircle(icon: CupertinoIcons.xmark, label: closeLabel, onTap: close),
    ],
  );
}

/// Lays the tools out in rows of three.
class ViewerQuickMenuGrid extends StatelessWidget {
  const ViewerQuickMenuGrid({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (var row = 0; row * 3 < children.length; row++) ...[
        if (row > 0) const SizedBox(height: 20),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var column = 0; column < 3; column++)
              Expanded(child: row * 3 + column < children.length ? children[row * 3 + column] : const SizedBox.shrink()),
          ],
        ),
      ],
    ],
  );
}

/// The quick menu rises from the bottom by its own height, and falls back the same way.
class ViewerMenuReveal extends StatelessWidget {
  const ViewerMenuReveal({super.key, required this.visible, required this.child});
  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: const Duration(milliseconds: 340),
    reverseDuration: const Duration(milliseconds: 260),
    switchInCurve: Curves.easeOutCubic,
    switchOutCurve: Curves.easeInCubic,
    transitionBuilder: (child, animation) => SlideTransition(
      position: Tween(begin: const Offset(0, 1.1), end: Offset.zero).animate(animation),
      child: FadeTransition(opacity: animation, child: child),
    ),
    layoutBuilder: (current, previous) => Stack(alignment: Alignment.bottomCenter, children: [...previous, ?current]),
    child: visible ? child : const SizedBox.shrink(key: ValueKey('hidden')),
  );
}
