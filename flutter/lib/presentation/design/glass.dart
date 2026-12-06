import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';

import 'tegnal_theme.dart';

/// The native app's `glassCapsule`, `glassCircle` and `glassSurface`: a blurred,
/// translucent surface with a hairline edge, drawn above scrolling content.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.shape, required this.child, this.blur = 6, this.elevated = false, this.blurs = true});

  const Glass.capsule({super.key, required this.child, this.blur = 6, this.elevated = false, this.blurs = true}) : shape = const StadiumBorder();
  const Glass.circle({super.key, required this.child, this.blur = 6, this.elevated = false}) : blurs = true, shape = const CircleBorder();
  Glass.surface({super.key, required this.child, double cornerRadius = 16, this.blur = 6, this.elevated = false})
    : blurs = true,
      shape = RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(cornerRadius)));

  final ShapeBorder shape;
  final Widget child;
  final double blur;

  /// Controls in a sheet sit on a lighter surface and read lighter, as they do on iOS.
  final bool elevated;

  /// Whether the surface blurs what is behind it. A small piece of glass that lies on a flat
  /// surface of the app's own (the lens of the mode switch on its grey capsule) has nothing to
  /// blur, and without the blur its colour cannot change with what is drawn or moving around it.
  final bool blurs;

  @override
  Widget build(BuildContext context) {
    final dark = CupertinoTheme.brightnessOf(context) == Brightness.dark;
    final fill = (elevated ? TegnalColors.elevatedGlassFill : TegnalColors.glassFill).resolveFrom(context);
    final stroke = TegnalColors.glassStroke.resolveFrom(context);
    final surface = DecoratedBox(
      decoration: ShapeDecoration(color: fill, shape: shape),
      position: DecorationPosition.background,
      child: CustomPaint(
        foregroundPainter: _GlassEdge(shape: shape, stroke: stroke, dark: dark),
        child: child,
      ),
    );
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        shadows: dark ? const [] : const [BoxShadow(color: Color(0x14000000), blurRadius: 16, offset: Offset(0, 4))],
      ),
      child: ClipPath(
        clipper: ShapeBorderClipper(shape: shape),
        child: blurs ? GlassBackdrop(sigma: blur, child: surface) : surface,
      ),
    );
  }
}

/// The blur behind a piece of glass. Every piece on one screen blurs a single shared copy of what is behind them:
/// each piece reading the screen again cost a mid-range phone more than half of its frame time while a list
/// scrolled under the header, the search field and the tab bar.
///
/// A screen pushed over another has a copy of its own, so its glass never shows the screen under it while the two
/// slide; the first screen of a tab shares the copy [GlassBackdropScope] gives the tab bar.
class GlassBackdrop extends StatelessWidget {
  const GlassBackdrop({super.key, required this.child, this.sigma = shared, this.enabled = true});
  final Widget child;
  final double sigma;
  final bool enabled;

  /// The blur every shared piece uses: pieces that share a copy must blur it alike.
  static const shared = 6.0;

  static final _keys = Expando<BackdropKey>();

  @override
  Widget build(BuildContext context) {
    final filter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
    // A stronger blur, as an alert's, reads the screen for itself.
    if (sigma != shared) return BackdropFilter(filter: filter, enabled: enabled, child: child);
    final route = ModalRoute.of(context);
    if (route == null || route.isFirst) return BackdropFilter.grouped(filter: filter, enabled: enabled, child: child);
    return BackdropFilter(filter: filter, enabled: enabled, backdropGroupKey: _keys[route] ??= BackdropKey(), child: child);
  }
}

/// Around a tab's screens and the bars over them, so their glass shares one copy of the screen behind.
class GlassBackdropScope extends StatefulWidget {
  const GlassBackdropScope({super.key, required this.child});
  final Widget child;

  @override
  State<GlassBackdropScope> createState() => _GlassBackdropScopeState();
}

class _GlassBackdropScopeState extends State<GlassBackdropScope> {
  // Kept, so the glass under it is not told of a new copy each time the scope is built again.
  final _key = BackdropKey();

  @override
  Widget build(BuildContext context) => BackdropGroup(backdropKey: _key, child: widget.child);
}

/// A hairline rim, brighter along the top edge like light catching glass.
class _GlassEdge extends CustomPainter {
  _GlassEdge({required this.shape, required this.stroke, required this.dark});
  final ShapeBorder shape;
  final Color stroke;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final path = shape.getInnerPath(rect.deflate(0.25));
    final highlight = dark ? const Color(0x24FFFFFF) : const Color(0x66FFFFFF);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75
      ..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, [highlight, stroke, stroke], [0, 0.45, 1]);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_GlassEdge old) => old.stroke != stroke || old.dark != dark || old.shape != shape;
}
