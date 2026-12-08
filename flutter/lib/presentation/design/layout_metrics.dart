import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/support/app_platform.dart';

/// How much room a window gives, by its width (iOS `LayoutClass`, docs/plans/large-screen.md). Screens split,
/// rather than stretch, as the class grows; compact is every phone and keeps today's layouts exactly.
///
/// It is the window's width, not the device's: a tablet in split screen or a desktop window moves between
/// classes while it runs. A sheet is narrower than its window, so what a sheet shows reads the class of
/// the nearest [MeasuresLayoutClass] (every app sheet has one) rather than the window's.
enum LayoutClass {
  /// Under 600: phones, a tablet's narrow split-screen pane.
  compact,

  /// 600–899: a small tablet upright, half a tablet in split screen, a phone on its side.
  medium,

  /// 900–1279: a large tablet either way up, a small desktop window. Two columns.
  regular,

  /// 1280 and over: a large tablet on its side, a large desktop window. Two columns and a side panel.
  wide;

  static LayoutClass ofWidth(double width) {
    if (width < 600) return compact;
    if (width < 900) return medium;
    if (width < 1280) return regular;
    return wide;
  }

  /// The class the widget at [context] lays out for: its sheet's, else the window's.
  static LayoutClass of(BuildContext context) =>
      _LayoutClassScope.maybeOf(context) ?? ofWidth(MediaQuery.sizeOf(context).width);

  /// The window's class, whatever sheet [context] is in.
  static LayoutClass ofWindow(BuildContext context) => ofWidth(MediaQuery.sizeOf(context).width);

  bool operator >=(LayoutClass other) => index >= other.index;
  bool operator <(LayoutClass other) => index < other.index;

  /// Room for a second column beside the content.
  bool get splits => this >= regular;
}

/// Whether the window takes a tablet's chrome, as iPadOS gives a regular-width window: tabs in a capsule at the
/// top with a sidebar button, sheets as centred cards. A tablet (shortest side 600 or more) or a computer, in a
/// window at least 600 wide; a phone, even on its side, and a narrow split-screen pane keep the phone's chrome.
bool usesTabletChrome(BuildContext context) => tabletChromeFor(MediaQuery.sizeOf(context), desktop: AppPlatform.isDesktop);

/// [usesTabletChrome] for a window [size], for tests and callers without a context.
bool tabletChromeFor(Size size, {required bool desktop}) => size.width >= 600 && (desktop || size.shortestSide >= 600);

/// The widths a column of content may grow to, in place of a different number on every screen.
/// Each is at least the widest iPhone (440), so no phone layout changes.
enum ReadableWidth {
  /// A notice, a tip, an empty or error state.
  notice(440),

  /// A form, a sheet's content, onboarding, a bar that should read as a control.
  form(560),

  /// Running text and lists: chat, settings pages, dashboards, lesson content.
  text(720),

  /// Rich panels mixing pictures and text: video details, reports.
  media(960);

  const ReadableWidth(this.value);
  final double value;
}

/// Keeps [child] no wider than [width], centred (or placed by [alignment]) in the room it is given.
class Readable extends StatelessWidget {
  const Readable(this.width, {super.key, required this.child, this.alignment = Alignment.topCenter});
  final ReadableWidth width;
  final AlignmentGeometry alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
        alignment: alignment,
        child: ConstrainedBox(constraints: BoxConstraints(maxWidth: width.value), child: child),
      );
}

/// Measures its own width and hands its [LayoutClass] to everything inside: for sheets, popovers and
/// panes narrower than the window.
class MeasuresLayoutClass extends StatelessWidget {
  const MeasuresLayoutClass({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) => _LayoutClassScope(
          layoutClass: constraints.hasBoundedWidth ? LayoutClass.ofWidth(constraints.maxWidth) : LayoutClass.ofWindow(context),
          child: child,
        ),
      );
}

class _LayoutClassScope extends InheritedWidget {
  const _LayoutClassScope({required this.layoutClass, required super.child});
  final LayoutClass layoutClass;

  static LayoutClass? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_LayoutClassScope>()?.layoutClass;

  @override
  bool updateShouldNotify(_LayoutClassScope old) => old.layoutClass != layoutClass;
}
