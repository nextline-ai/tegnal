import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../core/support/l10n.dart';
import '../design/glass.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../home/home_stage.dart';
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
        child: _aside(leading: true, Row(
          children: [
            if (onBack != null && backInTitle)
              BackTitleCapsule(title: title, onPressed: onBack!)
            else ...[
              if (onBack != null) ...[_BackButton(onPressed: onBack!), const SizedBox(width: 8)],
              TitleCapsule(title),
            ],
          ],
        )),
      ),
      if (onBack == null && showsModeSwitch)
        Positioned.fill(
          child: Align(
            alignment: Alignment.topCenter,
            child: AppModeSwitch(state: state),
          ),
        ),
      if (trailing != null) Positioned(right: 16, top: 0, child: _aside(leading: false, trailing!)),
    ],
  );

  /// While the mode switch is held its capsule widens over the bar, so the title and the actions
  /// slide off their own edge of the screen, glass and all, and come back once it has closed.
  Widget _aside(Widget child, {required bool leading}) {
    if (onBack != null || !showsModeSwitch) return child;
    return _SideAway(state: state, leading: leading, inset: 16, child: child);
  }

  static Widget _withBanner(BuildContext context, Widget bar, RootBanner? banner) {
    if (banner == null || banner.height == 0) return bar;
    return Column(mainAxisSize: MainAxisSize.min, children: [bar, banner.banner]);
  }
}

/// One of the bar's side items, which slides off its edge while the mode switch's capsule is wide.
class _SideAway extends StatefulWidget {
  const _SideAway({required this.state, required this.leading, required this.inset, required this.child});
  final AppState state;
  final bool leading;

  /// How far the item stands from its edge of the bar.
  final double inset;
  final Widget child;

  @override
  State<_SideAway> createState() => _SideAwayState();
}

class _SideAwayState extends State<_SideAway> with SingleTickerProviderStateMixin {
  late ValueListenable<bool> _away = AppModeSwitch.sidesAway(widget.state);

  /// 0 at rest, 1 off the screen. A bar built while the items are away starts with its own away.
  late final AnimationController _slide = AnimationController.unbounded(vsync: this, value: _away.value ? 1 : 0);
  bool _reducedMotion = false;

  /// Away quickly and without bounce; back more softly, with a slight one.
  static const _going = SpringDescription(mass: 1, stiffness: 340, damping: 34);
  static const _coming = SpringDescription(mass: 1, stiffness: 200, damping: 24);

  @override
  void initState() {
    super.initState();
    _away.addListener(_changed);
  }

  @override
  void didUpdateWidget(_SideAway old) {
    super.didUpdateWidget(old);
    if (old.state == widget.state) return;
    _away.removeListener(_changed);
    _away = AppModeSwitch.sidesAway(widget.state)..addListener(_changed);
    _slide.value = _away.value ? 1 : 0;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  @override
  void dispose() {
    _away.removeListener(_changed);
    _slide.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final target = _away.value ? 1.0 : 0.0;
    if (_reducedMotion) {
      _slide.value = target;
    } else {
      _slide.animateWith(SpringSimulation(_away.value ? _going : _coming, _slide.value, target, _slide.velocity));
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    // Away, the item cannot be tapped, even where its spring has not yet carried it off.
    ignoring: _away.value,
    child: AnimatedBuilder(
      animation: _slide,
      child: widget.child,
      builder: (context, child) => _Shifted(shift: _slide.value * (widget.leading ? -1 : 1), margin: widget.inset + 12, child: child),
    ),
  );
}

/// Moves its child sideways by [shift] times its own width plus [margin]. With the item's inset
/// and 12 pt more as the margin, a shift of one carries it clear of its edge.
class _Shifted extends SingleChildRenderObjectWidget {
  const _Shifted({required this.shift, required this.margin, super.child});
  final double shift, margin;

  @override
  _RenderShifted createRenderObject(BuildContext context) => _RenderShifted(shift, margin);

  @override
  void updateRenderObject(BuildContext context, _RenderShifted renderObject) => renderObject
    ..shift = shift
    ..margin = margin;
}

class _RenderShifted extends RenderProxyBox {
  _RenderShifted(this._shift, this._margin);
  double _shift, _margin;
  set shift(double value) {
    if (value == _shift) return;
    _shift = value;
    markNeedsPaint();
  }

  set margin(double value) {
    if (value == _margin) return;
    _margin = value;
    markNeedsPaint();
  }

  Offset get _offset => Offset(_shift * (_margin + size.width), 0);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child != null) context.paintChild(child!, offset + _offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    return result.addWithPaintOffset(offset: _offset, position: position, hitTest: (result, position) => child.hitTest(result, position: position));
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.translateByDouble(_offset.dx, 0, 0, 1);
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

/// The compact mode switch, built like the Camera app's mode selector: the lens stays in the
/// middle of the capsule and the row of mode icons slides under it, so the chosen mode is always
/// centred with one neighbour on each side. A tap on a neighbour brings it to the middle; a drag
/// moves the row with the finger and settles at the place it is let go over, and a short flick
/// that never left its place moves one place on.
class AppModeSwitch extends StatefulWidget {
  const AppModeSwitch({super.key, required this.state, this.modes = AppMode.values, this.preview = false});
  final AppState state;

  /// The modes offered. A preview of two libraries (statistics, the tutorial's pair) leaves the others out.
  final List<AppMode> modes;

  /// A preview (the tutorial, statistics) drives its own value, which changes at once.
  final bool preview;

  /// A tap moves the row first, in the bar on screen; the library follows once the row has
  /// arrived. Changing the library rebuilds the whole screen, and here every frame of the row's
  /// move is drawn by the same thread that does that work: a change made while the row is still
  /// moving (iOS, whose compositor carries the move, changes at 220 ms) drops the frames of the
  /// rest of the move. At 380 ms of the 420 ms move, a quarter of a point is left.
  static const commitDelay = Duration(milliseconds: 380);

  /// After a drag the wide capsule also has to close, in the bar it opened in.
  static const closingDelay = Duration(milliseconds: 380);

  /// The time the repeat guard reads. Tests replace it to cross the guard without waiting.
  @visibleForTesting
  static Duration Function()? debugInteractionClock;

  /// One place's width, the segment and the gap after it.
  static const step = 44.0;

  /// Three places wide at rest: the chosen mode with one neighbour on each side. Five while
  /// dragged, so every mode is in sight wherever the row stands.
  static const width = 136.0, expandedWidth = 224.0;

  static double position(AppMode mode, List<AppMode> modes) => math.max(0, modes.indexOf(mode)) * step;

  /// The mode whose place is nearest a position of the row.
  static AppMode modeAt(double position, List<AppMode> modes) => modes[(position / step).round().clamp(0, modes.length - 1)];

  /// Where a drag settles. Momentum alone never carries the row past a place, so a drag to the
  /// middle of three ends in the middle.
  static AppMode settle({required double origin, required double released, required double predicted, required List<AppMode> modes}) {
    final start = modeAt(origin, modes), end = modeAt(released, modes);
    if (end != start || (predicted - origin).abs() <= step / 2) return end;
    return modes[(modes.indexOf(start) + (predicted > origin ? 1 : -1)).clamp(0, modes.length - 1)];
  }

  /// True while a switch for [state] is held and wide, so the bar's other items can step aside.
  static ValueListenable<bool> widened(AppState state) => _ModeMotion.of(state).widened;

  /// True while the bar's other items are off the screen: from the start of a drag until the
  /// capsule has closed and, if the drag chose another mode, that library has slid in.
  static ValueListenable<bool> sidesAway(AppState state) => _ModeMotion.of(state).sidesAway;

  @override
  State<AppModeSwitch> createState() => _AppModeSwitchState();
}

/// A move of the row from one place to another.
class _ModeTransition {
  _ModeTransition(this.from, this.to);
  static const seconds = 0.42;

  /// How long the library takes to slide across once the mode has changed.
  static const librarySlide = Duration(milliseconds: 240);
  final double from, to;

  /// Set by the first frame that draws it, so every switch on screen samples one clock.
  Duration? started;

  /// A spring that never overshoots: quick off the mark, then a long soft landing.
  static double eased(double progress) {
    const k = 7.0;
    double spring(double p) => 1 - (1 + k * p) * math.exp(-k * p);
    return spring(progress.clamp(0, 1)) / spring(1);
  }

  double progress(Duration now) => started == null ? 0 : (now - started!).inMicroseconds / 1e6 / seconds;
  double position(Duration now) => from + (to - from) * eased(progress(now));
}

/// Each mode's header has its own switch, and another one appears as the mode changes. They all
/// share one motion per [AppState], so a newly visible switch continues the move or the drag
/// instead of replaying it.
class _ModeMotion extends ChangeNotifier {
  _ModeMotion(this._state) : _mode = _state.mode {
    _state.addListener(_stateChanged);
  }
  static final _motions = Expando<_ModeMotion>();
  static _ModeMotion of(AppState state) => _motions[state] ??= _ModeMotion(state);

  final AppState _state;
  AppMode _mode;
  List<AppMode> modes = AppMode.values;
  _ModeTransition? transition;
  double? resting;
  final widened = ValueNotifier(false);
  final sidesAway = ValueNotifier(false);
  final _clock = Stopwatch()..start();
  Duration? _lastInteraction;

  /// A mode that a tap or a drag has chosen and the library has not changed to yet. It lives
  /// here rather than in one switch, so a header that goes away cannot commit an old choice.
  AppMode? chosen;
  Timer? _commit, _returning;

  /// The library changed some other way while a choice was waiting: the choice is void.
  void _stateChanged() {
    if (_state.mode == _mode) return;
    _mode = _state.mode;
    if (chosen != null && chosen != _mode) cancelChoice();
  }

  /// Shows [mode] at once and changes the library to it after [delay]. A later choice replaces
  /// this one; only the last lands.
  void choose(AppMode mode, {required Duration after, required void Function(AppMode) commit}) {
    _commit?.cancel();
    _returning?.cancel();
    chosen = mode;
    notifyListeners();
    _commit = Timer(after, () {
      _commit = null;
      if (chosen != mode) return;
      chosen = null;
      commit(mode);
      notifyListeners();
      if (!sidesAway.value) return;
      // The side items come back once the new library has slid in.
      _returning = Timer(_ModeTransition.librarySlide + const Duration(milliseconds: 60), returnSides);
    });
  }

  void cancelChoice() {
    _commit?.cancel();
    _commit = null;
    if (chosen != null) {
      chosen = null;
      notifyListeners();
    }
    returnSides();
  }

  void returnSides() {
    if (sidesAway.value && !widened.value && chosen == null) sidesAway.value = false;
  }

  double positionOf(AppMode mode, Duration now) => transition?.position(now) ?? resting ?? AppModeSwitch.position(mode, modes);

  void move(AppMode mode, Duration now, {required bool reducedMotion}) {
    final target = AppModeSwitch.position(mode, modes);
    if (reducedMotion) {
      transition = null;
      resting = target;
      notifyListeners();
      return;
    }
    if (transition?.to == target) return;
    final from = positionOf(mode, now);
    resting = target;
    transition = (from - target).abs() < 0.001 ? null : _ModeTransition(from, target);
    notifyListeners();
  }

  void drag(double position) {
    transition = null;
    resting = position.clamp(0, AppModeSwitch.step * (modes.length - 1));
    notifyListeners();
  }

  void finish(_ModeTransition ended) {
    if (transition != ended) return;
    transition = null;
    notifyListeners();
  }

  void expand(bool on) {
    if (on) {
      _returning?.cancel();
      sidesAway.value = true;
    }
    if (widened.value == on) return;
    widened.value = on;
    notifyListeners();
  }

  /// A second tap within 220 ms of the last change is a repeat, not a new choice.
  bool acceptInteraction() {
    final now = AppModeSwitch.debugInteractionClock?.call() ?? _clock.elapsed, last = _lastInteraction;
    if (last != null && now - last < const Duration(milliseconds: 220)) return false;
    _lastInteraction = now;
    return true;
  }
}

class _AppModeSwitchState extends State<AppModeSwitch> with TickerProviderStateMixin {
  late _ModeMotion _motion;
  late final Ticker _ticker = createTicker(_tick);
  late final AnimationController _expansion = AnimationController.unbounded(vsync: this);
  double? _origin, _startX, _dragX;
  bool _reducedMotion = false;

  List<AppMode> get _modes => widget.modes;

  /// What the switch shows: a choice still on its way to the library counts from the moment it is made.
  AppMode get _current {
    final mode = _motion.chosen ?? widget.state.mode;
    return _modes.contains(mode) ? mode : _modes.first;
  }

  /// Only the switch being held opens; the others on the same state stay as they are.
  bool _ownsWidening = false;
  double _expansionTarget = 0;

  /// The time of the frame being drawn, or of the last one between frames.
  static Duration get _now => SchedulerBinding.instance.currentSystemFrameTimeStamp;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  void _attach() {
    _motion = _ModeMotion.of(widget.state)..modes = _modes;
    // The row's first move starts from where it rests, not from where it is going.
    _motion.resting ??= AppModeSwitch.position(_current, _modes);
    _motion.addListener(_motionChanged);
    widget.state.addListener(_stateChanged);
    if (_motion.transition != null) _ticker.start();
  }

  void _detach() {
    _motion.removeListener(_motionChanged);
    widget.state.removeListener(_stateChanged);
    // A switch that goes away while held closes the capsule, so the bar's items come back.
    _cancelDrag();
  }

  @override
  void didUpdateWidget(AppModeSwitch old) {
    super.didUpdateWidget(old);
    if (old.state != widget.state) {
      old.state.removeListener(_stateChanged);
      _motion.removeListener(_motionChanged);
      _attach();
    } else {
      _motion.modes = _modes;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  @override
  void dispose() {
    _detach();
    _ticker.dispose();
    _expansion.dispose();
    super.dispose();
  }

  void _stateChanged() {
    if (_origin != null) return;
    _motion.move(_current, _now, reducedMotion: _reducedMotion);
  }

  void _motionChanged() {
    if (!mounted) return;
    if (_motion.transition != null && !_ticker.isActive) _ticker.start();
    if (_motion.transition == null && _ticker.isActive) _ticker.stop();
    final target = _motion.widened.value && _ownsWidening ? 1.0 : 0.0;
    if (target != _expansionTarget) {
      _expansionTarget = target;
      if (_reducedMotion) {
        _expansion.value = target;
      } else {
        // A spring with iOS's response of 0.34 s and damping of 0.8.
        const response = 0.34;
        final stiffness = math.pow(2 * math.pi / response, 2).toDouble();
        final spring = SpringDescription.withDampingRatio(mass: 1, stiffness: stiffness, ratio: 0.8);
        _expansion.animateWith(SpringSimulation(spring, _expansion.value, target, _expansion.velocity));
      }
    }
    setState(() {});
  }

  void _tick(Duration _) {
    final transition = _motion.transition;
    if (transition == null) return;
    final now = _now;
    transition.started ??= now;
    if (transition.progress(now) >= 1) {
      _motion.finish(transition);
    } else {
      setState(() {});
    }
  }

  AppMode _neighbor(AppMode current, int step, {required bool wraps}) {
    final index = _modes.indexOf(current) + step;
    if (wraps) return _modes[(index + _modes.length) % _modes.length];
    return _modes[index.clamp(0, _modes.length - 1)];
  }

  /// A drag has already shown where it will land, so letting go is never dropped as a repeat.
  void _change(AppMode mode, {bool coalesces = true}) {
    final current = _current;
    if (mode == current || !(_motion.acceptInteraction() || !coalesces)) {
      _motion.move(current, _now, reducedMotion: _reducedMotion);
      _motion.returnSides();
      return;
    }
    // The row starts moving now; the state change that follows finds it already on its way.
    _motion.move(mode, _now, reducedMotion: _reducedMotion);
    final state = widget.state;
    if (widget.preview || _reducedMotion) {
      _motion.cancelChoice();
      state.mode = mode;
      return;
    }
    // The switch finishes moving in the bar it is in before the library, and its bar, change:
    // a tap's slide, or after a drag the capsule closing.
    _motion.choose(mode, after: coalesces ? AppModeSwitch.commitDelay : AppModeSwitch.closingDelay, commit: (mode) => state.mode = mode);
  }

  void _dragStart(DragStartDetails details) {
    _origin = _motion.positionOf(_current, _now);
    _startX = _dragX = details.globalPosition.dx;
    _ownsWidening = true;
    _motion.expand(true);
  }

  void _dragUpdate(DragUpdateDetails details) {
    final origin = _origin;
    if (origin == null) return;
    _dragX = details.globalPosition.dx;
    final before = AppModeSwitch.modeAt(_motion.positionOf(_current, _now), _modes);
    // The row follows the finger, so the modes run the other way from the drag.
    _motion.drag(origin - (_dragX! - _startX!));
    if (AppModeSwitch.modeAt(_motion.positionOf(_current, _now), _modes) != before) HapticFeedback.selectionClick();
  }

  void _dragEnd(DragEndDetails details) {
    final origin = _origin;
    if (origin == null) return;
    final translation = _dragX! - _startX!;
    _release();
    final released = origin - translation;
    _change(
      AppModeSwitch.settle(origin: origin, released: released, predicted: released - (details.primaryVelocity ?? 0) * 0.1, modes: _modes),
      coalesces: false,
    );
  }

  /// A drag that ends without a release, or a switch that goes away while held, keeps the mode.
  void _cancelDrag() {
    final held = _ownsWidening;
    _release();
    if (held) _motion.returnSides();
  }

  /// Ends this switch's drag, if it has one, and closes the capsule.
  void _release() {
    final held = _origin != null;
    _origin = _startX = _dragX = null;
    if (!_ownsWidening) return;
    _ownsWidening = false;
    _motion.expand(false);
    if (held) _motion.move(_current, _now, reducedMotion: _reducedMotion);
  }

  static String _title(AppMode mode) => L10n.text(switch (mode) {
    AppMode.manga => 'Comics Mode',
    AppMode.booru => 'Image Mode',
    AppMode.video => 'Video Mode',
  });

  /// Each mode's colour when chosen, from the same system colours as the folders.
  static CupertinoDynamicColor _chosenColor(AppMode mode) => switch (mode) {
    AppMode.manga => SystemColors.blue,
    AppMode.booru => SystemColors.yellow,
    AppMode.video => SystemColors.orange,
  };

  static (IconData, IconData) _icons(AppMode mode) => switch (mode) {
    AppMode.manga => (Symbols.book, Symbols.bookFill),
    AppMode.booru => (Symbols.photo, Symbols.photoFill),
    AppMode.video => (CupertinoIcons.play_rectangle, CupertinoIcons.play_rectangle_fill),
  };

  @override
  Widget build(BuildContext context) {
    final current = _current;
    final now = _now;
    final dark = CupertinoTheme.brightnessOf(context) == Brightness.dark;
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
      // The way back to the home scene the swipe from the bottom takes, where that scene is in use.
      customSemanticsActions: HomeStage.shared.enabled && HomeStage.shared.goHome != null
          ? {CustomSemanticsAction(label: L10n.text('Back to the Start')): () => HomeStage.shared.goHome?.call()}
          : null,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // A tap brings the mode it lands on to the middle. The whole capsule answers, so the
        // padding and the rounded ends choose the nearest place rather than doing nothing.
        onTapUp: (details) => _change(AppModeSwitch.modeAt(AppModeSwitch.position(current, _modes) + details.localPosition.dx - AppModeSwitch.width / 2, _modes)),
        onHorizontalDragStart: _dragStart,
        onHorizontalDragUpdate: _dragUpdate,
        onHorizontalDragEnd: _dragEnd,
        onHorizontalDragCancel: _cancelDrag,
        // The switch takes three places in the layout; the wide capsule overflows both sides alike.
        child: SizedBox(
          width: AppModeSwitch.width,
          height: 44,
          child: OverflowBox(
            maxWidth: AppModeSwitch.expandedWidth,
            child: AnimatedBuilder(
              animation: _expansion,
              builder: (context, _) {
                final open = _expansion.value;
                final capsule = AppModeSwitch.width + (AppModeSwitch.expandedWidth - AppModeSwitch.width) * open;
                final lens = _ModeStripPainter.lensSize(open);
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    // A lightly blurred, see-through grey behind: the library scrolling under the bar
                    // stays readable, and in dark mode the capsule keeps the shade it had. The glass
                    // is the lens in front.
                    ClipPath(
                      clipper: const ShapeBorderClipper(shape: StadiumBorder()),
                      child: BackdropFilter(
                        filter: ui.ImageFilter.blur(sigmaX: 5, sigmaY: 5),
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: dark ? const Color(0x801F1F1F) : const Color(0x66E0E0E0)),
                          child: SizedBox(width: capsule, height: 44),
                        ),
                      ),
                    ),
                    // The lens never moves: only the row slides under it, and it grows while held.
                    // It lies on the grey capsule, so it does not blur the screen behind: its colour
                    // stays the same while the row, the capsule and the bar's items move around it.
                    Glass.capsule(blurs: false, child: SizedBox.fromSize(size: lens)),
                    CustomPaint(
                      size: const Size(AppModeSwitch.expandedWidth, 44),
                      painter: _ModeStripPainter(
                        icons: [for (final mode in _modes) _icons(mode)],
                        position: _motion.positionOf(current, now),
                        open: open,
                        capsule: capsule,
                        label: TegnalColors.label.resolveFrom(context),
                        chosen: [for (final mode in _modes) _chosenColor(mode).resolveFrom(context)],
                      ),
                    ),
                    // The capsule's two ends shade a little, icons and all, so the row seems to turn
                    // away under the lens: black in dark mode, white in light mode.
                    IgnorePointer(
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: const StadiumBorder(),
                          gradient: LinearGradient(
                            colors: dark
                                ? const [Color(0x52000000), Color(0x1A000000), Color(0x00000000), Color(0x00000000), Color(0x1A000000), Color(0x52000000)]
                                : const [Color(0x52FFFFFF), Color(0x1AFFFFFF), Color(0x00FFFFFF), Color(0x00FFFFFF), Color(0x1AFFFFFF), Color(0x52FFFFFF)],
                            stops: const [0, 0.16, 0.32, 0.68, 0.84, 1],
                          ),
                        ),
                        child: SizedBox(width: capsule, height: 44),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The switch's moving icons: two identical rows that move as one under the lens. The outlined
/// row shows everywhere but under the lens, the filled row in each mode's colour only under it, so an icon
/// changes colour as it crosses the lens edge.
class _ModeStripPainter extends CustomPainter {
  _ModeStripPainter({
    required this.icons,
    required this.position,
    required this.open,
    required this.capsule,
    required this.label,
    required this.chosen,
  });
  final List<(IconData, IconData)> icons;
  final double position, open, capsule;
  final Color label;
  /// Each mode's colour when chosen, in the same order as the icons.
  final List<Color> chosen;

  /// The same size as the icons of the bar's action group ([ToolbarIconButton]).
  static const iconSize = 22.0;

  /// The lens grows from 42 by 38 to 52 by 42 while the row is held.
  static Size lensSize(double open) => Size(42 + 10 * open, 38 + 4 * open);

  RRect _lens(Size size) {
    final lens = lensSize(open);
    return RRect.fromRectAndRadius(Rect.fromCenter(center: size.center(Offset.zero), width: lens.width, height: lens.height), Radius.circular(lens.height / 2));
  }

  void _row(Canvas canvas, Size size, {required bool filled, required List<Color> colors}) {
    for (final (index, (outline, fill)) in icons.indexed) {
      final icon = filled ? fill : outline;
      final color = colors[index < colors.length ? index : colors.length - 1];
      final painter = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(
          text: String.fromCharCode(icon.codePoint),
          style: TextStyle(fontFamily: icon.fontFamily, package: icon.fontPackage, fontSize: iconSize, height: 1, color: color),
        ),
      )..layout();
      final center = Offset(size.width / 2 + index * AppModeSwitch.step - position, size.height / 2);
      painter.paint(canvas, center - Offset(painter.width / 2, painter.height / 2));
      painter.dispose();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final lens = _lens(size);
    canvas.saveLayer(bounds, Paint());
    canvas.save();
    canvas.clipPath(Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(bounds)
      ..addRRect(lens));
    _row(canvas, size, filled: false, colors: [label]);
    canvas.restore();
    canvas.save();
    canvas.clipRRect(lens);
    _row(canvas, size, filled: true, colors: chosen);
    canvas.restore();
    // Icons fade out over the last 10 pt towards each end of the capsule rather than being cut off.
    final fade = capsule - 4, left = (size.width - fade) / 2;
    final edge = 10 / fade;
    canvas.drawRect(
      bounds,
      Paint()
        ..blendMode = BlendMode.dstIn
        ..shader = ui.Gradient.linear(
          Offset(left, 0),
          Offset(left + fade, 0),
          const [Color(0x00000000), Color(0xFF000000), Color(0xFF000000), Color(0x00000000)],
          [0, edge, 1 - edge, 1],
          TileMode.decal,
        ),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ModeStripPainter old) =>
      old.position != position ||
      old.open != open ||
      old.capsule != capsule ||
      old.label != label ||
      !listEquals(old.chosen, chosen) ||
      !listEquals(old.icons, icons);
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
