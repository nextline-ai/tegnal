import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../home/home_stage.dart';
import '../home/home_travel.dart';
import '../study_mode/study_kit.dart';
import 'app_state.dart';

/// The app's keyboard commands (iOS `AppCommands`, docs/plans/large-screen.md phase 3), for a tablet's keyboard,
/// Windows and Linux. Ctrl takes the place of ⌘ (on a Mac build ⌘ works as well):
///
/// - Ctrl+, Settings
/// - Ctrl+1–4 Saved, Explore, Tags, Smart
/// - Ctrl+Alt+1–3 the viewing modes, in the mode switch's order
/// - Ctrl+Alt+L learning mode
/// - Ctrl+F Explore, with the keyboard in its search field
///
/// They reach the library the way Siri does on iOS (`SiriNavigator`), so each works from the home scene and
/// learning mode as well.
abstract final class AppCommands {
  /// Ctrl+F: the search field of the Explore on screen takes the keyboard ([FocusesOnSearchCommand]).
  static final search = ValueNotifier<int>(0);

  /// Opens the library, on [mode] and [tab] when given: out of the home scene or learning mode first.
  static void showLibrary(AppState state, {AppMode? mode, AppTab? tab}) {
    if (mode != null) state.mode = mode;
    if (tab != null) state.tab = tab;
    final stage = HomeStage.shared;
    if (stage.enabled) {
      if (stage.moving) return;
      if (stage.place == HomePlace.home) {
        stage.travelQuickly?.call(HomeRealm.library);
      } else if (stage.place == HomePlace.study) {
        stage.leaveStudy();
      }
    } else if (StudyMode.shared.active) {
      StudyMode.shared.leave();
    }
  }

  /// Opens learning mode on the course last used.
  static void showLearning() {
    final stage = HomeStage.shared;
    if (stage.enabled) {
      if (stage.moving) return;
      if (stage.place == HomePlace.home) {
        stage.travelQuickly?.call(HomeRealm.study);
      } else if (stage.place == HomePlace.library) {
        stage.enterStudy();
      }
    } else if (!StudyMode.shared.active) {
      StudyMode.shared.enter();
    }
  }

  /// Opens Explore, then asks its search field to take the keyboard once the tab shows.
  static void startSearch(AppState state) {
    final stage = HomeStage.shared;
    // From the home scene or learning mode the library arrives after its journey.
    final travels = stage.enabled && stage.place != HomePlace.library;
    showLibrary(state, tab: AppTab.works);
    final wait = travels ? (HomeTravel.quickDuration * 1000).round() + 150 : 350;
    Future<void>.delayed(Duration(milliseconds: wait), () => search.value++);
  }

  /// Every command with its keys, ⌘ added on a Mac build.
  static Map<ShortcutActivator, VoidCallback> bindings(AppState state) {
    final mac = defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;
    final commands = <(LogicalKeyboardKey, bool, VoidCallback)>[
      (LogicalKeyboardKey.comma, false, () => showLibrary(state, tab: AppTab.settings)),
      (LogicalKeyboardKey.digit1, false, () => showLibrary(state, tab: AppTab.folders)),
      (LogicalKeyboardKey.digit2, false, () => showLibrary(state, tab: AppTab.works)),
      (LogicalKeyboardKey.digit3, false, () => showLibrary(state, tab: AppTab.artists)),
      (LogicalKeyboardKey.digit4, false, () => showLibrary(state, tab: AppTab.insights)),
      for (final (index, mode) in AppMode.values.indexed)
        (const [LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3][index], true, () => showLibrary(state, mode: mode)),
      (LogicalKeyboardKey.keyL, true, showLearning),
      (LogicalKeyboardKey.keyF, false, () => startSearch(state)),
    ];
    return {
      for (final (key, alt, action) in commands) ...{
        SingleActivator(key, control: true, alt: alt): action,
        if (mac) SingleActivator(key, meta: true, alt: alt): action,
      },
    };
  }
}

/// For a screen with a search field: puts the keyboard in [focusNode] on Ctrl+F while [state]'s screen shows, as
/// [FocusesOnSearchCommand] does. Call the returned function from `dispose`.
VoidCallback watchSearchCommand(State state, FocusNode focusNode) {
  void requested() {
    if (!state.mounted || !_showing(state.context)) return;
    focusNode.requestFocus();
  }

  AppCommands.search.addListener(requested);
  return () => AppCommands.search.removeListener(requested);
}

/// A library kept alive behind another mode or tab, or under a pushed screen, is not showing.
bool _showing(BuildContext context) => TickerMode.valuesOf(context).enabled && ModalRoute.of(context)?.isCurrent != false;

/// Listens for the app's commands everywhere under it.
class AppCommandKeys extends StatelessWidget {
  const AppCommandKeys({super.key, required this.state, required this.child});
  final AppState state;
  final Widget child;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(bindings: AppCommands.bindings(state), child: child);
}

/// Puts the keyboard in [focusNode], a search field, when Ctrl+F is pressed while the field's screen shows. A
/// library kept alive behind another mode or tab does not take the keyboard from the one showing.
class FocusesOnSearchCommand extends StatefulWidget {
  const FocusesOnSearchCommand({super.key, required this.focusNode, required this.child});
  final FocusNode focusNode;
  final Widget child;

  @override
  State<FocusesOnSearchCommand> createState() => _FocusesOnSearchCommandState();
}

class _FocusesOnSearchCommandState extends State<FocusesOnSearchCommand> {
  @override
  void initState() {
    super.initState();
    AppCommands.search.addListener(_requested);
  }

  @override
  void dispose() {
    AppCommands.search.removeListener(_requested);
    super.dispose();
  }

  void _requested() {
    if (!mounted || !_showing(context)) return;
    widget.focusNode.requestFocus();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
