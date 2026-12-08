import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';

import 'layout_metrics.dart';
import 'tegnal_theme.dart';

/// The iOS 26 large sheet (`.appSheet` with the large detent): it rises from the bottom to
/// just below the status bar with 40 pt top corners, over a darkened screen, and a
/// downward drag or a tap above it dismisses it.
///
/// [medium] is the medium detent instead: about half the screen, floating 8 pt inside the
/// screen edges with every corner rounded.
///
/// On a tablet or a computer ([usesTabletChrome]) a sheet is a card in the middle of the window with every
/// corner rounded, as iPadOS presents one, never a bar across the whole width: a form sheet
/// ([AppSheetCard.form]) for most, a page sheet ([AppSheetCard.page]) when [page] is set, for a screen
/// with room for two columns such as work information. Either way, what the sheet shows lays out for the
/// sheet's own width ([MeasuresLayoutClass]), not the window's.
Future<T?> showAppSheet<T>(
  BuildContext context, {
  required Widget Function(BuildContext context, ScrollController controller) builder,
  bool grabber = false,
  bool medium = false,
  bool page = false,
}) => Navigator.of(context, rootNavigator: true).push<T>(_AppSheetRoute<T>(builder: builder, grabber: grabber, medium: medium, page: page));

const double _cornerRadius = 40;
const double _mediumCornerRadius = 38;
const double _mediumInset = 8;

/// A sheet's card on a tablet or a computer, after iPadOS 26: the form sheet, at most 580 wide and 760 tall,
/// and the page sheet, at most 960 wide and nearly the window's height; each stays 32 inside the window's
/// edges (below the status bar at the top) and rounds every corner by 38, the floating sheet's radius.
abstract final class AppSheetCard {
  static const double formWidth = 580;
  static const double formHeight = 760;
  static const double pageWidth = 960;
  static const double margin = 32;
  static const double radius = _mediumCornerRadius;

  /// A medium sheet keeps to about half a phone's screen.
  static const double mediumHeight = 480;

  /// The card's size in a window of [size] with [padding] for the system bars, above a keyboard [keyboard] tall.
  static Size of(Size size, EdgeInsets padding, {bool page = false, bool medium = false, double keyboard = 0}) {
    final top = math.max(margin, padding.top + 8);
    final bottom = math.max(margin, padding.bottom + 8);
    final room = math.max(0.0, size.height - keyboard - top - bottom);
    final width = math.max(0.0, math.min(size.width - margin * 2, page ? pageWidth : formWidth));
    final height = page ? room : math.min(room, medium ? mediumHeight : formHeight);
    return Size(width, height);
  }
}

/// A medium sheet's glass: what lies behind it shows through, blurred.
const mediumSheetGlass = Color(0x1F303032);

class _AppSheetRoute<T> extends PopupRoute<T> {
  _AppSheetRoute({required this.builder, this.grabber = false, this.medium = false, this.page = false});
  final Widget Function(BuildContext context, ScrollController controller) builder;
  final bool medium;
  final bool page;

  /// `.presentationDragIndicator(.visible)`.
  final bool grabber;

  @override
  Color? get barrierColor => const Color(0x66000000);
  @override
  bool get barrierDismissible => true;
  @override
  String? get barrierLabel => 'Dismiss';
  @override
  Duration get transitionDuration => const Duration(milliseconds: 420);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 300);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) => _SheetBody(route: this);

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic, reverseCurve: Curves.easeInCubic);
    return SlideTransition(
      position: Tween(begin: const Offset(0, 1), end: Offset.zero).animate(curved),
      child: child,
    );
  }
}

class _SheetBody extends StatefulWidget {
  const _SheetBody({required this.route});
  final _AppSheetRoute route;

  @override
  State<_SheetBody> createState() => _SheetBodyState();
}

class _SheetBodyState extends State<_SheetBody> {
  final _controller = ScrollController();
  double _drag = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _dragUpdate(DragUpdateDetails details) => setState(() => _drag = math.max(0, _drag + details.delta.dy));

  void _dragEnd(DragEndDetails details, double height) {
    if (_drag > height * 0.25 || (details.primaryVelocity ?? 0) > 700) {
      Navigator.of(context).pop();
    } else {
      setState(() => _drag = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final medium = widget.route.medium;
    final card = usesTabletChrome(context);
    final cardSize = card ? AppSheetCard.of(media.size, media.padding, page: widget.route.page, medium: medium, keyboard: media.viewInsets.bottom) : null;
    final height = cardSize?.height ?? (medium ? media.size.height * 0.516 : media.size.height - media.padding.top);
    final radius = card || medium ? const BorderRadius.all(Radius.circular(_mediumCornerRadius)) : const BorderRadius.vertical(top: Radius.circular(_cornerRadius));
    // On a tablet the card sits in the middle of the room left above the keyboard, so the keyboard never covers it.
    final cardTop = math.max(AppSheetCard.margin, media.padding.top + 8);
    final cardBottom = math.max(AppSheetCard.margin, media.padding.bottom + 8) + media.viewInsets.bottom;
    return Padding(
      padding: card
          ? EdgeInsets.only(top: cardTop, bottom: cardBottom)
          : medium
          ? EdgeInsets.fromLTRB(_mediumInset, 0, _mediumInset, _mediumInset + media.viewInsets.bottom)
          : EdgeInsets.zero,
      child: Align(
        alignment: card ? Alignment.center : Alignment.bottomCenter,
        child: AnimatedContainer(
          duration: _drag == 0 ? const Duration(milliseconds: 250) : Duration.zero,
          curve: Curves.easeOut,
          transform: Matrix4.translationValues(0, _drag, 0),
          width: cardSize?.width,
          height: height,
          child: NotificationListener<ScrollNotification>(
            // Pulling down at the top of the content drags the sheet, as on iOS.
            onNotification: (notification) {
              if (notification is OverscrollNotification &&
                  notification.metrics.axis == Axis.vertical &&
                  notification.overscroll < 0 &&
                  notification.dragDetails != null) {
                setState(() => _drag = math.max(0, _drag - notification.overscroll));
              } else if (notification is ScrollEndNotification && _drag > 0) {
                _dragEnd(DragEndDetails(primaryVelocity: notification.dragDetails?.primaryVelocity), height);
              }
              return false;
            },
            child: GestureDetector(
              onVerticalDragUpdate: _dragUpdate,
              onVerticalDragEnd: (details) => _dragEnd(details, height),
              child: ClipRSuperellipse(
                borderRadius: radius,
                child: BackdropFilter(
                  enabled: medium,
                  filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    // A card floats clear of the system bars, so nothing inside it makes room for them.
                    removeBottom: card,
                    removeLeft: card,
                    removeRight: card,
                    child: Stack(
                      children: [
                        // The keyboard shortens the sheet's content, so a focused field scrolls above it.
                        Positioned.fill(
                          bottom: medium || card ? 0 : media.viewInsets.bottom,
                          // Read from the inner context: the outer one still carries the status bar's inset.
                          child: Builder(
                            builder: (inner) => MediaQuery.removeViewInsets(
                              context: inner,
                              removeBottom: true,
                              // The content stops at its top instead of bouncing, so a pull down there moves the sheet from anywhere on
                              // it, as an iOS sheet does; only the bar at the top did before.
                              child: ScrollConfiguration(
                                behavior: const _SheetScrollBehavior(),
                                // A sheet is narrower than its window: what it shows lays out for its own width.
                                child: MeasuresLayoutClass(child: Builder(builder: (context) => widget.route.builder(context, _controller))),
                              ),
                            ),
                          ),
                        ),
                        if (widget.route.grabber)
                          Positioned(
                            top: 5,
                            left: 0,
                            right: 0,
                            child: Center(
                              child: Container(
                                width: 36,
                                height: 5,
                                decoration: ShapeDecoration(color: TegnalColors.tertiaryLabel.resolveFrom(context), shape: const StadiumBorder()),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Sheet content: bounces at its bottom as everywhere, but stops at its top, where a pull down belongs to the sheet.
class _SheetScrollBehavior extends CupertinoScrollBehavior {
  const _SheetScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) => const _TopHeldPhysics(parent: AlwaysScrollableScrollPhysics());
}

class _TopHeldPhysics extends BouncingScrollPhysics {
  const _TopHeldPhysics({super.parent});

  @override
  _TopHeldPhysics applyTo(ScrollPhysics? ancestor) => _TopHeldPhysics(parent: buildParent(ancestor));

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    if (position.axis == Axis.vertical && value < position.pixels && position.pixels <= position.minScrollExtent) {
      return value - position.pixels;
    }
    if (position.axis == Axis.vertical && value < position.minScrollExtent && position.minScrollExtent < position.pixels) {
      return value - position.minScrollExtent;
    }
    return super.applyBoundaryConditions(position, value);
  }
}
