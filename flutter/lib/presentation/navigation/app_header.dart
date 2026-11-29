import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/support/l10n.dart';
import '../design/glass.dart';
import '../design/symbols.dart';
import '../design/tegnal_theme.dart';
import 'app_state.dart';
import '../../core/support/privacy_settings.dart';

/// Height of the root navigation bar below the status bar.
const double rootBarHeight = 54;

/// A notice every root tab shows under its bar, such as the import reminder, as the native
/// root header's top safe-area inset. Pushed screens never show it.
class RootBanner extends InheritedWidget {
  const RootBanner({super.key, required this.banner, required this.height, required super.child});
  final Widget banner;
  final double height;

  static RootBanner? _of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<RootBanner>();

  @override
  bool updateShouldNotify(RootBanner old) => old.height != height || old.banner != banner;
}

/// Where a screen's content starts below the bar, and below a root banner for root tabs.
double rootContentTop(BuildContext context, {bool pushed = false}) =>
    MediaQuery.paddingOf(context).top + rootBarHeight + (pushed ? 0 : RootBanner._of(context)?.height ?? 0);

/// The top of every root screen: a title capsule on the leading side and the
/// mode switch in the title position, floating above content without a bar background.
class RootHeader extends StatelessWidget {
  const RootHeader({
    super.key,
    required this.title,
    required this.state,
    this.trailing,
    this.onBack,
    this.backInTitle = false,
    this.showsModeSwitch = true,
    this.showsBanner = true,
  });
  final String title;
  final AppState state;
  final Widget? trailing;

  /// A pushed screen shows a back button before its title and no mode switch.
  final VoidCallback? onBack;

  /// Saved works put the chevron inside the title capsule instead of its own circle.
  final bool backInTitle;
  final bool showsModeSwitch;

  /// The Smart tab's root shows no [RootBanner], as its native header has no inset.
  final bool showsBanner;

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final banner = onBack == null && showsBanner ? RootBanner._of(context) : null;
    final bar = Padding(
      padding: EdgeInsets.only(top: top),
      child: SizedBox(
        height: rootBarHeight,
        // The bar's capsules never overlap, so they share one backdrop.
        child: BackdropGroup(child: _barStack(context)),
      ),
    );
    return _withBanner(context, bar, banner);
  }

  Widget _barStack(BuildContext context) => Stack(
    children: [
      Positioned(
        left: 16,
        top: 0,
        child: Row(
          children: [
            if (onBack != null && backInTitle)
              BackTitleCapsule(title: title, onPressed: onBack!)
            else ...[
              if (onBack != null) ...[_BackButton(onPressed: onBack!), const SizedBox(width: 8)],
              TitleCapsule(title),
            ],
          ],
        ),
      ),
      if (onBack == null && showsModeSwitch)
        Positioned.fill(
          child: Align(
            alignment: Alignment.topCenter,
            child: AppModeSwitch(state: state),
          ),
        ),
      if (trailing != null) Positioned(right: 16, top: 0, child: trailing!),
    ],
  );

  static Widget _withBanner(BuildContext context, Widget bar, RootBanner? banner) {
    if (banner == null || banner.height == 0) return bar;
    return Column(mainAxisSize: MainAxisSize.min, children: [bar, banner.banner]);
  }
}

/// `LiquidGlassTitleCapsule` inside a toolbar's glass: 15 pt bold, 44 pt tall.
class TitleCapsule extends StatelessWidget {
  const TitleCapsule(this.title, {super.key});
  final String title;

  @override
  Widget build(BuildContext context) => Glass.capsule(
    child: SizedBox(
      height: 44,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20.5),
        child: Center(
          widthFactor: 1,
          // Every root title shows when nothing is being recorded.
          child: ValueListenableBuilder<bool>(
            valueListenable: PrivacySettings.incognito,
            builder: (context, incognito, _) {
              final label = TegnalColors.label.resolveFrom(context);
              final text = Text(title, style: TegnalType.style(15, weight: FontWeight.w700, color: label));
              if (!incognito) return text;
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(label: L10n.text('Incognito Mode'), child: Icon(CupertinoIcons.eye_slash, size: 15, color: label)),
                  const SizedBox(width: 5),
                  text,
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

/// The compact mode switch: a 42×38 segment for each library and a white thumb that slides
/// between them. A tap chooses the place it lands on, anywhere on the capsule; a drag settles at the
/// place it is let go over, and a short flick that never left its place moves one place on.
class AppModeSwitch extends StatefulWidget {
  const AppModeSwitch({super.key, required this.state, this.modes = AppMode.values});
  final AppState state;

  /// The modes offered. A preview of two libraries (statistics, the tutorial's pair) leaves the others out.
  final List<AppMode> modes;

  /// One place's width, the segment and the gap after it.
  static const step = 44.0;

  static double position(AppMode mode, List<AppMode> modes) => math.max(0, modes.indexOf(mode)) * step;

  /// The mode whose place is nearest a thumb position.
  static AppMode modeAt(double position, List<AppMode> modes) => modes[(position / step).round().clamp(0, modes.length - 1)];

  /// Where a drag settles. Momentum alone never carries the thumb past a place, so a drag to the
  /// middle of three ends in the middle.
  static AppMode settle({required double origin, required double released, required double predicted, required List<AppMode> modes}) {
    final start = modeAt(origin, modes), end = modeAt(released, modes);
    if (end != start || (predicted - origin).abs() <= step / 2) return end;
    return modes[(modes.indexOf(start) + (predicted > origin ? 1 : -1)).clamp(0, modes.length - 1)];
  }

  @override
  State<AppModeSwitch> createState() => _AppModeSwitchState();
}

class _AppModeSwitchState extends State<AppModeSwitch> {
  /// Each mode's header has its own switch, and the other one appears as the mode changes.
  /// Sharing the drag keeps that one's thumb under the finger too, so it continues from
  /// where the drag let go instead of sliding over from the old side.
  static final _drag = ValueNotifier<double?>(null);
  static double? _origin;

  double? get _dragPosition => _drag.value;
  List<AppMode> get _modes => widget.modes;
  double get _end => AppModeSwitch.step * (_modes.length - 1);

  void _change(AppMode mode) {
    _drag.value = null;
    _origin = null;
    widget.state.mode = mode;
  }

  AppMode _neighbor(AppMode current, int step, {required bool wraps}) {
    final index = _modes.indexOf(current) + step;
    if (wraps) return _modes[(index + _modes.length) % _modes.length];
    return _modes[index.clamp(0, _modes.length - 1)];
  }

  static String _title(AppMode mode) => L10n.text(switch (mode) {
    AppMode.manga => 'Comics Mode',
    AppMode.booru => 'Image Mode',
    AppMode.video => 'Video Mode',
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.state, _drag]),
      builder: (context, _) {
        final current = _modes.contains(widget.state.mode) ? widget.state.mode : _modes.first;
        final position = _dragPosition ?? AppModeSwitch.position(current, _modes);
        return Semantics(
          button: true,
          label: L10n.text('Switch Modes'),
          value: _title(current),
          hint: L10n.text(_modes.length > 2 ? 'Tap or swipe to switch between comics, images and videos.' : 'Tap or swipe to switch between comics and images.'),
          // One element: activating it moves on to the next mode, and a swipe up or down steps through them.
          onTap: () => _change(_neighbor(current, 1, wraps: true)),
          increasedValue: _title(_neighbor(current, 1, wraps: false)),
          decreasedValue: _title(_neighbor(current, -1, wraps: false)),
          onIncrease: () => _change(_neighbor(current, 1, wraps: false)),
          onDecrease: () => _change(_neighbor(current, -1, wraps: false)),
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // The whole capsule answers, so the padding, the gaps and the rounded ends choose the nearest place.
            onTapUp: (details) => _change(AppModeSwitch.modeAt(details.localPosition.dx - 3 - 21, _modes)),
            onHorizontalDragStart: (_) => _origin = _dragPosition ?? AppModeSwitch.position(current, _modes),
            onHorizontalDragUpdate: (details) => _drag.value = ((_dragPosition ?? AppModeSwitch.position(current, _modes)) + details.delta.dx).clamp(0, _end),
            onHorizontalDragEnd: (details) {
              final origin = _origin ?? AppModeSwitch.position(current, _modes);
              final released = _dragPosition ?? origin;
              _change(AppModeSwitch.settle(origin: origin, released: released, predicted: released + (details.primaryVelocity ?? 0) * 0.1, modes: _modes));
            },
            onHorizontalDragCancel: () {
              _drag.value = null;
              _origin = null;
            },
            child: Glass.capsule(
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: SizedBox(
                  width: AppModeSwitch.step * _modes.length - 2,
                  height: 38,
                  child: Stack(
                    children: [
                      AnimatedPositioned(
                        duration: _dragPosition == null ? const Duration(milliseconds: 320) : Duration.zero,
                        curve: Curves.easeOutCubic,
                        left: position,
                        top: 0,
                        child: const DecoratedBox(
                          decoration: ShapeDecoration(
                            color: Color(0xFFFFFFFF),
                            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(19))),
                          ),
                          child: SizedBox(width: 42, height: 38),
                        ),
                      ),
                      Row(
                        children: [
                          for (final (index, mode) in _modes.indexed) ...[
                            if (index > 0) const SizedBox(width: 2),
                            switch (mode) {
                              AppMode.manga => _segment(current == mode, Symbols.bookFill, Symbols.book),
                              AppMode.booru => _segment(current == mode, Symbols.photoFill, Symbols.photo),
                              AppMode.video => _segment(current == mode, CupertinoIcons.play_rectangle_fill, CupertinoIcons.play_rectangle),
                            },
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _segment(bool selected, IconData filled, IconData outlined) =>
      SizedBox(width: 42, height: 38, child: Icon(selected ? filled : outlined, size: 23, color: selected ? const Color(0xFF000000) : const Color(0xFF8E8E93)));
}

/// The iOS 26 back button: a chevron in its own glass circle.
class _BackButton extends StatelessWidget {
  const _BackButton({required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: L10n.text('Back'),
    excludeSemantics: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: Glass.circle(
        child: SizedBox.square(dimension: 44, child: Icon(CupertinoIcons.chevron_left, size: 22, color: TegnalColors.label.resolveFrom(context))),
      ),
    ),
  );
}

/// `WorksGridView`'s back button: a bold chevron and the folder's name in one glass capsule.
class BackTitleCapsule extends StatelessWidget {
  const BackTitleCapsule({super.key, required this.title, required this.onPressed});
  final String title;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    return Semantics(
      button: true,
      label: L10n.text('Back'),
      value: title,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Glass.capsule(
          child: SizedBox(
            height: 44,
            child: Padding(
              padding: const EdgeInsets.only(left: 13, right: 15),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.chevron_left, size: 17, color: label, fontWeight: FontWeight.w700),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.45),
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TegnalType.style(15, weight: FontWeight.w700, color: label),
                    ),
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

/// `AppToolbarActions`: toolbar buttons sharing one 44 pt glass capsule, 40 pt apart.
class ToolbarGroup extends StatelessWidget {
  const ToolbarGroup({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Glass.capsule(
    child: SizedBox(
      height: 44,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8.5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (index, child) in children.indexed) ...[if (index > 0) const SizedBox(width: 4), child],
          ],
        ),
      ),
    ),
  );
}

/// One icon in a [ToolbarGroup]; a null action dims it.
class ToolbarIconButton extends StatelessWidget {
  const ToolbarIconButton({super.key, required this.label, required this.onPressed, this.icon, this.symbol, this.size = 22});
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Widget Function(Color color)? symbol;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = TegnalColors.label.resolveFrom(context).withValues(alpha: onPressed == null ? 0.3 : 1);
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: SizedBox(
          width: 36,
          height: 44,
          child: Center(
            child: symbol?.call(color) ?? Icon(icon, size: size, color: color),
          ),
        ),
      ),
    );
  }
}
