import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/grouped_form.dart';
import '../design/layout_metrics.dart';
import '../design/tegnal_theme.dart';
import '../navigation/app_header.dart';
import '../navigation/app_state.dart';
import '../navigation/tab_navigator.dart';

/// Settings in two columns on a wide window, as the system Settings app on iPad: the list stays on the left and the
/// page it opens shows on the right, with its own pushes (iOS `SettingsSplit`, docs/plans/large-screen.md, phase 4).
/// A compact or medium window keeps the single stack every phone has.
///
/// The list column's navigator hands every page pushed onto it to the page column, where it starts that column over:
/// each mode's rows keep pushing as they always have, and land beside the list. The row that pushed it is marked.
class SettingsSplit extends ChangeNotifier {
  String? _selected;
  String? _pending;
  Route<Object?>? _page;
  int _generation = 0;

  /// The id of the list row whose page shows, if a row opened it.
  String? get selected => _selected;

  /// The page the page column starts with, and how many times it has started over.
  Route<Object?>? get page => _page;
  int get generation => _generation;

  bool isShowing(String id) => _selected == id;

  /// Runs a list row's action. A page it pushes shows beside the list, and marks [id] while it does.
  void tapping(String id, VoidCallback action) {
    final outer = _pending;
    _pending = id;
    try {
      action();
    } finally {
      _pending = outer;
    }
  }

  /// Drops the page without telling anyone: its column is gone (the window stopped splitting).
  void _forget() {
    _selected = null;
    _page = null;
  }

  void _show(Route<Object?> route) {
    _selected = _pending;
    _page = route;
    _generation++;
    notifyListeners();
  }

  /// The split whose list [context] is in; null in a single stack, in the page column and in sheets.
  static SettingsSplit? listOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_SettingsListScope>()?.notifier;

  /// Whether the widget at [context] is the page a split Settings shows beside its list (not a page pushed from it).
  static bool isPageRoot(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SettingsPageScope>() != null && (ModalRoute.of(context)?.isFirst ?? false);

  /// Whether the root header at [context] draws the mode switch: not in a split list, where the window draws it.
  static bool showsModeSwitch(BuildContext context) => listOf(context) == null;
}

class _SettingsListScope extends InheritedNotifier<SettingsSplit> {
  const _SettingsListScope({required SettingsSplit split, required super.child}) : super(notifier: split);
}

class _SettingsPageScope extends InheritedWidget {
  const _SettingsPageScope({required super.child});

  @override
  bool updateShouldNotify(_SettingsPageScope old) => false;
}

/// Stands where each mode's Settings tab had its [TabNavigator].
class SettingsSplitHost extends StatefulWidget {
  const SettingsSplitHost({super.key, required this.state, required this.active, required this.builder});

  /// For the mode switch, drawn over the whole window in the split.
  final AppState state;
  final bool active;

  /// The Settings list, the tab's root.
  final WidgetBuilder builder;

  /// The list column: as wide as the largest phone's Settings, a little more on a wide window.
  static double listWidth(LayoutClass layoutClass) => layoutClass == LayoutClass.wide ? 400 : 360;

  /// The page column's widest: a reading width of rows and the list's own margins on each side.
  static double get pageWidth => ReadableWidth.text.value + 40;

  @override
  State<SettingsSplitHost> createState() => _SettingsSplitHostState();
}

class _SettingsSplitHostState extends State<SettingsSplitHost> {
  final _split = SettingsSplit();
  final _list = GlobalKey<NavigatorState>();

  /// The page column's navigator, new for each page the list opens.
  var _pages = GlobalKey<NavigatorState>();
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _split.addListener(_changed);
  }

  @override
  void dispose() {
    _split.removeListener(_changed);
    _split.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (_generation != _split.generation) {
        _generation = _split.generation;
        _pages = GlobalKey<NavigatorState>();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final layoutClass = LayoutClass.of(context);
    if (!layoutClass.splits) {
      // A page shown beside the list went with its column: a split again opens on the first page.
      _split._forget();
      return TabNavigator(active: widget.active, builder: widget.builder);
    }
    final media = MediaQuery.of(context);
    return Stack(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: SettingsSplitHost.listWidth(layoutClass),
              child: MeasuresLayoutClass(
                child: _SettingsListScope(
                  split: _split,
                  child: _ListNavigator(
                    key: _list,
                    split: _split,
                    onGenerateRoute: (settings) => CupertinoPageRoute<void>(settings: settings, builder: widget.builder),
                  ),
                ),
              ),
            ),
            Container(width: 0.5, color: TegnalColors.separator.resolveFrom(context)),
            Expanded(
              child: ColoredBox(
                color: FormColors.listBackground.resolveFrom(context),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: SettingsSplitHost.pageWidth),
                    child: MeasuresLayoutClass(
                      child: NavigatorPopHandler<Object?>(
                        enabled: widget.active,
                        onPopWithResult: (_) => _pages.currentState?.maybePop(),
                        child: _SettingsPageScope(
                          // A new page starts the column's own pushes over.
                          child: _PageNavigator(
                            key: _pages,
                            onGenerateInitialRoutes: (navigator, name) => [
                              _split.page ?? PageRouteBuilder<void>(pageBuilder: (context, _, _) => const SizedBox.shrink()),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        // Where it is on every other tab: the middle of the window, in the bar's row.
        Positioned(
          left: 0,
          right: 0,
          top: media.padding.top,
          height: rootBarHeight,
          child: Align(
            alignment: Alignment.topCenter,
            child: AppModeSwitch(state: widget.state),
          ),
        ),
      ],
    );
  }
}

/// The list column's navigator: a page pushed onto it shows in the page column instead.
class _ListNavigator extends Navigator {
  const _ListNavigator({super.key, required this.split, super.onGenerateRoute});
  final SettingsSplit split;

  @override
  NavigatorState createState() => _ListNavigatorState();
}

class _ListNavigatorState extends NavigatorState {
  @override
  Future<T?> push<T extends Object?>(Route<T> route) {
    if (route is PageRoute<T>) {
      if (!route.fullscreenDialog) {
        (widget as _ListNavigator).split._show(route);
        return route.popped;
      }
      // A full-screen cover opens over both columns, as it covers the one column of a single stack.
      final root = Navigator.of(context, rootNavigator: true);
      if (root != this) return root.push(route);
    }
    // Popups (menus, alerts) open where they always have.
    return super.push(route);
  }
}

/// The page column's navigator: the page beside the list stays. A page that closes itself (as it would leave a single
/// stack) leaves the column as it is instead of empty.
class _PageNavigator extends Navigator {
  const _PageNavigator({super.key, super.onGenerateInitialRoutes});

  @override
  NavigatorState createState() => _PageNavigatorState();
}

class _PageNavigatorState extends NavigatorState {
  @override
  void pop<T extends Object?>([T? result]) {
    if (canPop()) super.pop(result);
  }
}
