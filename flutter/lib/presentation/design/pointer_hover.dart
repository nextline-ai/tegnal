import 'package:cupertino_ui/cupertino_ui.dart';

import 'tegnal_theme.dart';

/// iPadOS `.hoverEffect(.highlight)`: a mouse or trackpad pointer over the card lays a faint veil on it, in the
/// card's corners. Touch never hovers, so a phone draws nothing more than before.
class HoverHighlight extends StatefulWidget {
  const HoverHighlight({super.key, required this.child, this.radius = 12});
  final Widget child;
  final double radius;

  @override
  State<HoverHighlight> createState() => _HoverHighlightState();
}

class _HoverHighlightState extends State<HoverHighlight> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: _hovered
        ? DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: ShapeDecoration(
              color: TegnalColors.label.resolveFrom(context).withValues(alpha: 0.08),
              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(widget.radius))),
            ),
            child: widget.child,
          )
        : widget.child,
  );
}

/// iPadOS `.hoverEffect(.lift)`: the card under a pointer grows a little and casts a soft shadow.
class HoverLift extends StatefulWidget {
  const HoverLift({super.key, required this.child, this.radius = 16});
  final Widget child;
  final double radius;

  @override
  State<HoverLift> createState() => _HoverLiftState();
}

class _HoverLiftState extends State<HoverLift> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: AnimatedScale(
      scale: _hovered ? 1.04 : 1,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(widget.radius))),
          shadows: _hovered ? const [BoxShadow(color: Color(0x40000000), blurRadius: 18, offset: Offset(0, 8))] : const [],
        ),
        child: widget.child,
      ),
    ),
  );
}
