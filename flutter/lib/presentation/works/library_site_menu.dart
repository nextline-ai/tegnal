import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/support/l10n.dart';
import '../design/context_menu.dart';
import '../design/glass.dart';
import '../design/pull_down_menu.dart' show anchorRectOf;
import '../design/symbols.dart';
import '../navigation/app_header.dart' show ToolbarGroup, ToolbarIconButton;
import '../settings/website_setup.dart' show WebsiteConnect;

/// One connected website a library screen can show.
class LibrarySite {
  const LibrarySite({required this.id, required this.name});
  final String id;
  final String name;
}

/// How a screen picks among its websites.
sealed class LibrarySitePicking {
  const LibrarySitePicking();
}

/// Any number at once, each a switch.
class LibrarySitesSeveral extends LibrarySitePicking {
  const LibrarySitesSeveral({required this.isOn, required this.toggle});
  final bool Function(String id) isOn;
  final void Function(String id) toggle;
}

/// One at a time.
class LibrarySitesOne extends LibrarySitePicking {
  const LibrarySitesOne({required this.selected, required this.select});
  final String? selected;
  final void Function(String id) select;
}

/// How the menu's button sits in the bar.
enum LibrarySiteMenuStyle {
  /// Inside a [ToolbarGroup] beside other buttons.
  grouped,

  /// In a capsule of its own.
  alone,

  /// A lone button in a glass pill barely wider than it is tall, as image mode's Explore has it.
  pill,
}

/// `LibrarySiteMenu`: the server-rack menu at the end of every library screen's bar, in all three
/// modes: which of the connected websites the screen shows, anything the screen adds, and Connect a
/// Website. Image mode's server menu, with the websites and how they are picked given by each mode.
class LibrarySiteMenu extends StatelessWidget {
  const LibrarySiteMenu({
    super.key,
    required this.sites,
    required this.picking,
    required this.label,
    this.extra = const [],
    this.style = LibrarySiteMenuStyle.grouped,
    this.connect,
    this.connectFolder,
  });

  final List<LibrarySite> sites;
  final LibrarySitePicking picking;

  /// What a screen reader says: the kind of list, then what is chosen.
  final String label;

  /// The screen's own items, between the websites and Connect a Website.
  final List<ContextMenuAction> extra;
  final LibrarySiteMenuStyle style;

  /// Opens Connect a Website; the shared sheet when null.
  final void Function(BuildContext context)? connect;

  /// Offers connecting a folder on this device as one more site of this library.
  final void Function(BuildContext context)? connectFolder;

  void _open(BuildContext context) {
    final picking = this.picking;
    final connect = this.connect ?? WebsiteConnect.open;
    showActionMenu(
      context,
      anchor: anchorRectOf(context),
      actions: [
        for (final site in sites)
          ContextMenuAction(
            title: site.name,
            checked: switch (picking) {
              LibrarySitesSeveral(:final isOn) => isOn(site.id),
              LibrarySitesOne(:final selected) => selected == site.id,
            },
            onSelected: () => switch (picking) {
              LibrarySitesSeveral(:final toggle) => toggle(site.id),
              LibrarySitesOne(:final select) => select(site.id),
            },
          ),
        for (final (index, item) in extra.indexed)
          index == 0 && sites.isNotEmpty
              ? ContextMenuAction(
                  title: item.title,
                  icon: item.icon,
                  symbol: item.symbol,
                  onSelected: item.onSelected,
                  destructive: item.destructive,
                  checked: item.checked,
                  subtitle: item.subtitle,
                  startsSection: true,
                )
              : item,
        ContextMenuAction(
          title: L10n.text('Connect a Website'),
          icon: CupertinoIcons.plus,
          startsSection: extra.isEmpty && sites.isNotEmpty,
          onSelected: connect == null ? null : () => connect(context),
        ),
        if (connectFolder case final connectFolder?)
          ContextMenuAction(title: L10n.text('Connect a Folder'), icon: CupertinoIcons.folder_badge_plus, onSelected: () => connectFolder(context)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final button = Builder(
      builder: (context) => ToolbarIconButton(
        label: label,
        // The same mark in every library: which websites this screen shows.
        symbol: (color) => ServerRackSymbol(size: 22, color: color),
        onPressed: () => _open(context),
      ),
    );
    return switch (style) {
      LibrarySiteMenuStyle.grouped => button,
      LibrarySiteMenuStyle.alone => ToolbarGroup(children: [button]),
      LibrarySiteMenuStyle.pill => Glass.capsule(
        child: SizedBox(width: 48, height: 44, child: Center(child: button)),
      ),
    };
  }
}
