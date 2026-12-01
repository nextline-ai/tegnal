import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/support/l10n.dart';
import '../design/glass.dart';
import '../design/symbols.dart';
import '../design/tegnal_theme.dart';
import '../../core/content/reading_queue.dart';
import '../content/reading_queue_views.dart';
import 'app_state.dart';
import 'site_cooldown_notice.dart';

/// Height of the floating tab bar, and its distance from the bottom edge on a phone.
const double tabBarHeight = 62;
const double _tabBarGap = 21;

/// The bar on its side, as iOS 26 draws it on an iPhone turned sideways (measured on an iPhone 18
/// Pro, 874×402 pt): a 44 pt capsule 20 pt above the bottom edge and 38 pt in from the leading
/// side, only as wide as its tabs, each with its symbol beside its title; Smart's 44 pt circle
/// sits alone 38 pt in from the trailing side. A tablet turned sideways gets the same bar.
const double compactTabBarHeight = 44;
const double _compactBottomGap = 20;
const double _compactSideGap = 38;

/// Up Next rides 14 pt above the bar on its side (78 pt above the bottom edge on iOS).
const double _compactAccessoryGap = 14;

/// Whether the tabs take their sideways form: the screen is wider than it is tall.
bool tabBarIsCompact(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width > size.height;
}

double _barHeight(BuildContext context) => tabBarIsCompact(context) ? compactTabBarHeight : tabBarHeight;

/// Space a scrolling root screen leaves under its content for the floating tab bar, and for the
/// Up Next bar above it while works wait.
double tabBarClearance(BuildContext context) => _barHeight(context) + _bottomGap(context) + 16 + ReadingQueueInset.of(context);

double _bottomGap(BuildContext context) => tabBarIsCompact(context) ? _compactBottomGap : math.max(_tabBarGap, MediaQuery.paddingOf(context).bottom - 13);

/// Room between the top of the tab bar and a bar riding above it.
double _accessoryGap(BuildContext context) => tabBarIsCompact(context) ? _compactAccessoryGap : 8;

/// Distance of the sideways bar from a side: iOS keeps it 38 pt in, clear of a navigation bar
/// Android puts along that side.
double _compactSide(BuildContext context, double padding) => math.max(_compactSideGap, padding + 8);

/// The Up Next bar is about as wide as on the largest phone, so on a tablet it reads as a player
/// rather than a banner across the screen.
const double _queueBarMaximumWidth = 560;
double _queueBarInset(BuildContext context) => math.max(_tabBarGap, (MediaQuery.sizeOf(context).width - _queueBarMaximumWidth) / 2);

/// Where a bar above the tabs sits: its distance from the bottom edge, and from each side.
double rootAccessoryBottom(BuildContext context) => _bottomGap(context) + _barHeight(context) + _accessoryGap(context);
double rootAccessoryInset(BuildContext context) => _queueBarInset(context);

/// The root of each library: five destinations kept alive while switching, under
/// the iOS 26 floating tab bar with Smart in its own circle.
class RootTabView extends StatelessWidget {
  const RootTabView({
    super.key,
    required this.state,
    required this.pages,
    this.queue,
    this.readQueued,
    this.showQueue,
    this.pageInset,
    this.accessory,
    this.listenable,
    this.showsSiteCooldown = false,
  });
  final AppState state;

  /// Image and video mode: a notice above the tabs while a website pauses picture downloads.
  final bool showsSiteCooldown;
  final Map<AppTab, Widget> pages;

  /// A library with its own bar above the tabs (video mode's Up Next and small player) says how much
  /// room its lists leave for it, and draws it, with whatever it shows over the tabs, above the tab bar.
  final double Function()? pageInset;
  final Widget Function(BuildContext context)? accessory;

  /// What [pageInset] follows.
  final Listenable? listenable;

  /// Comics' Up Next, which sits above the tabs where a music app keeps what plays next.
  final ReadingQueue? queue;
  final void Function(BuildContext context, int id)? readQueued;
  final void Function(BuildContext context)? showQueue;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([state, ?queue, ?listenable]),
      builder: (context, _) {
        final tabs = AppTab.values;
        final queue = this.queue;
        final next = queue?.items.firstOrNull;
        // The bar steps aside while a work is carried to the larger panel in its place.
        // Settings has no works to queue, and the bar would cover its lower rows, so it steps aside there.
        final showsBar = next != null && queue?.carried == null && state.tab != AppTab.settings;
        final inset = pageInset?.call() ?? (queue == null || queue.isEmpty ? 0.0 : readingQueueBarHeight + 8);
        return Stack(
          children: [
            Positioned.fill(
              // Lists end above the bar and notices rise above it. The room follows the list, not
              // a carried work, so the screen never shifts under the finger.
              child: IndexedStack(
                index: tabs.indexOf(state.tab),
                children: [for (final tab in tabs) ReadingQueueInset(height: tab == AppTab.settings ? 0 : inset, child: pages[tab] ?? const SizedBox.shrink())],
              ),
            ),
            if (queue != null)
              Positioned(
                left: _queueBarInset(context),
                right: _queueBarInset(context),
                bottom: rootAccessoryBottom(context),
                child: IgnorePointer(
                  ignoring: !showsBar,
                  child: AnimatedSlide(
                    offset: showsBar ? Offset.zero : const Offset(0, 0.4),
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    child: AnimatedOpacity(
                      opacity: showsBar ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: next == null
                          ? const SizedBox(height: readingQueueBarHeight)
                          : ReadingQueueBar(queue: queue, next: next, read: (id) => readQueued?.call(context, id), showList: () => showQueue?.call(context)),
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 0,
              right: 0,
              bottom: _bottomGap(context),
              child: FloatingTabBar(state: state),
            ),
            if (queue != null)
              Positioned.fill(
                child: ReadingQueueCarryOverlay(queue: queue, bottom: _bottomGap(context) + _barHeight(context) + 4),
              ),
            if (showsSiteCooldown)
              Positioned(left: 0, right: 0, bottom: rootAccessoryBottom(context) + (pageInset == null ? 0 : inset), child: const SiteCooldownNotice()),
            if (accessory case final accessory?) Positioned.fill(child: accessory(context)),
          ],
        );
      },
    );
  }
}

class _TabItem {
  const _TabItem(this.tab, this.title, this.icon);
  final AppTab tab;
  final String title;
  final IconData icon;
}

/// The floating tab bar. As on iOS 26, a finger can slide along the capsule: the selection
/// follows it, each tab it crosses ticks, and the tab under it opens when it lifts.
class FloatingTabBar extends StatefulWidget {
  const FloatingTabBar({super.key, required this.state});
  final AppState state;

  @override
  State<FloatingTabBar> createState() => _FloatingTabBarState();
}

class _FloatingTabBarState extends State<FloatingTabBar> {
  /// The finger's position along the tabs while it slides, and the tab under it.
  double? _dragX;
  int? _hovered;

  AppState get state => widget.state;

  List<_TabItem> get _items {
    return [
      _TabItem(AppTab.folders, L10n.text('Saved'), Symbols.folderFill),
      _TabItem(AppTab.works, L10n.text('Explore'), Symbols.globe),
      _TabItem(AppTab.artists, L10n.text('Tags'), Symbols.tagFill),
      _TabItem(AppTab.settings, L10n.text('Settings'), Symbols.gearshapeFill),
    ];
  }

  void _slide(double x, double slot, int count) {
    final hovered = (x / slot).floor().clamp(0, count - 1);
    if (hovered != _hovered) HapticFeedback.selectionClick();
    setState(() {
      _dragX = x;
      _hovered = hovered;
    });
  }

  void _lift(List<_TabItem> items) {
    final hovered = _hovered;
    setState(() {
      _dragX = null;
      _hovered = null;
    });
    if (hovered != null) state.tab = items[hovered].tab;
  }

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final label = TegnalColors.label.resolveFrom(context);
    final items = _items;
    final current = items.indexWhere((item) => item.tab == state.tab);
    final active = _hovered ?? current;
    if (tabBarIsCompact(context)) {
      return _compactBar(context, items, active, tint, label);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: _tabBarGap),
      // The tab capsule and the Smart circle sit apart, so they share one backdrop.
      child: BackdropGroup(
        child: Row(
          children: [
            Expanded(
              child: Glass.capsule(
                child: SizedBox(
                  height: tabBarHeight,
                  child: Padding(padding: const EdgeInsets.all(4), child: _track(context, items, active, tint, label, compact: false)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            _smart(tint, label, dimension: tabBarHeight, iconSize: 27),
          ],
        ),
      ),
    );
  }

  /// The bar on its side: a capsule only as wide as its tabs at the leading side, Smart's circle
  /// at the trailing side, each tab's symbol beside its title. Every tab gets the widest title's
  /// room, so a finger sliding along the capsule meets them at even steps.
  Widget _compactBar(BuildContext context, List<_TabItem> items, int active, Color tint, Color label) {
    final padding = MediaQuery.paddingOf(context);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    var widest = 0.0;
    for (final item in items) {
      final painter = TextPainter(
        text: TextSpan(text: item.title, style: _TabButton.compactTitleStyle(label)),
        textDirection: direction,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    final slot = _TabButton.compactLeading + _TabButton.compactIconSize + _TabButton.compactIconGap + widest.ceilToDouble() + _TabButton.compactTrailing;
    return Padding(
      padding: EdgeInsets.only(left: _compactSide(context, padding.left), right: _compactSide(context, padding.right)),
      child: BackdropGroup(
        child: SizedBox(
          height: compactTabBarHeight,
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  // Titles too long for a narrow screen shrink the capsule rather than run past Smart.
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Glass.capsule(
                      key: const ValueKey('tabBar.compactCapsule'),
                      child: SizedBox(
                        width: slot * items.length + 8,
                        height: compactTabBarHeight,
                        child: Padding(padding: const EdgeInsets.all(4), child: _track(context, items, active, tint, label, compact: true)),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _smart(tint, label, dimension: compactTabBarHeight, iconSize: _TabButton.compactIconSize),
            ],
          ),
        ),
      ),
    );
  }

  /// The tabs inside the capsule, the selection under them, and the slide along them.
  Widget _track(BuildContext context, List<_TabItem> items, int active, Color tint, Color label, {required bool compact}) {
    final selection = TegnalColors.glassSelection.resolveFrom(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final slot = constraints.maxWidth / items.length;
        final dragX = _dragX;
        // Following the finger, the selection stays whole inside the capsule.
        final left = dragX == null ? slot * math.max(0, active) : (dragX - slot / 2).clamp(0.0, constraints.maxWidth - slot);
        // On its side the selection sits a little inside its tab, as on iOS.
        final inset = compact ? 2.0 : 0.0;
        final tabs = Row(
          children: [
            for (final (index, item) in items.indexed)
              Expanded(
                child: _TabButton(
                  title: item.title,
                  selected: state.tab == item.tab,
                  color: index == active ? tint : label,
                  compact: compact,
                  onTap: () => state.tab = item.tab,
                  icon: Icon(item.icon, size: compact ? _TabButton.compactIconSize : 27, color: index == active ? tint : label),
                ),
              ),
          ],
        );
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (details) => _slide(details.localPosition.dx, slot, items.length),
          onHorizontalDragUpdate: (details) => _slide(details.localPosition.dx, slot, items.length),
          onHorizontalDragEnd: (_) => _lift(items),
          onHorizontalDragCancel: () => setState(() {
            _dragX = null;
            _hovered = null;
          }),
          child: Stack(
            children: [
              if (active >= 0)
                AnimatedPositioned(
                  duration: dragX == null ? const Duration(milliseconds: 260) : Duration.zero,
                  curve: Curves.easeOutCubic,
                  left: left + inset,
                  top: 0,
                  bottom: 0,
                  width: slot - inset * 2,
                  child: AnimatedScale(
                    scale: dragX == null ? 1 : 1.06,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOut,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(color: selection, shape: const StadiumBorder()),
                    ),
                  ),
                ),
              // On its side the row fills the capsule's height, so each symbol and title sit on its middle
              // line; unpositioned, the row kept only its own height at the top of the stack.
              if (compact) Positioned.fill(child: tabs) else tabs,
            ],
          ),
        );
      },
    );
  }

  Widget _smart(Color tint, Color label, {required double dimension, required double iconSize}) {
    return Semantics(
      button: true,
      selected: state.tab == AppTab.insights,
      label: L10n.text('Smart'),
      child: GestureDetector(
        onTap: () => state.tab = AppTab.insights,
        child: Glass.circle(
          child: SizedBox.square(
            dimension: dimension,
            child: Center(
              child: IntelligenceSymbol(size: iconSize, color: state.tab == AppTab.insights ? tint : label),
            ),
          ),
        ),
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({required this.title, required this.selected, required this.color, required this.onTap, required this.icon, this.compact = false});
  final String title;
  final bool selected;
  final Color color;
  final VoidCallback onTap;
  final Widget icon;

  /// On its side the symbol sits beside the title instead of above it.
  final bool compact;

  /// The sideways tab, measured on iOS 26: a 20 pt symbol, 10 pt to a 12 pt title, with 8 pt
  /// before the symbol and 13 pt after the title.
  static const double compactIconSize = 20;
  static const double compactIconGap = 10;
  static const double compactLeading = 8;
  static const double compactTrailing = 13;
  static TextStyle compactTitleStyle(Color color) => TegnalType.style(12, weight: FontWeight.w600, color: color);

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: title,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: compact
            ? Padding(
                padding: const EdgeInsetsDirectional.only(start: compactLeading, end: compactTrailing),
                child: Row(
                  children: [
                    icon,
                    const SizedBox(width: compactIconGap),
                    Flexible(
                      child: Text(title, maxLines: 1, overflow: TextOverflow.clip, softWrap: false, style: compactTitleStyle(color)),
                    ),
                  ],
                ),
              )
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  icon,
                  const SizedBox(height: 2),
                  Text(
                    title,
                    maxLines: 1,
                    style: TegnalType.style(10, weight: FontWeight.w600, color: color),
                  ),
                ],
              ),
      ),
    );
  }
}
