import 'dart:async';

import '../content/explore_view.dart' show ComicSiteMenu;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/content/recent_works.dart';
import '../../core/content/site_favorites_sync.dart';
import '../../core/storage/app_database.dart';
import '../../core/storage/folder_rules.dart';
import '../../core/support/l10n.dart';
import '../../domain/models.dart';
import '../design/context_menu.dart';
import '../design/symbols.dart';
import '../design/tegnal_theme.dart';
import '../navigation/app_header.dart';
import '../navigation/app_state.dart';
import '../navigation/root_tab_view.dart';
import '../settings/recent_works_page.dart';
import '../works/artwork_grid.dart';
import '../works/search_controls.dart';
import 'folder_name_prompt.dart';
import 'library_routes.dart';
import 'local_thumbnail.dart';
import '../design/alert_dialog.dart';
import '../booru/censor_settings_view.dart';
import '../design/pointer_hover.dart';

/// `FoldersView`: the comics library's folders as bento cards, with the saved-works search.
class FoldersView extends StatefulWidget {
  const FoldersView({super.key, required this.state, required this.routes});
  final AppState state;
  final LibraryRoutes routes;

  @override
  State<FoldersView> createState() => _FoldersViewState();
}

class _FoldersViewState extends State<FoldersView> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  List<Folder> _folders = [];

  /// The Downloads folder, which like Unfiled is kept while it holds works.
  int? _downloadsFolder;
  Map<int, List<Work>> _previews = {};

  AppDatabase get _database => widget.routes.database;

  /// Commits from imports and the cover queue, gathered so a fill redraws the folders at most a
  /// few times a second.
  StreamSubscription<int>? _libraryChanges;
  Timer? _pendingReload;

  /// The app's recent works, which Saved can show as a folder.
  RecentWorks? get _recents => RecentWorks.shared;
  bool get _showsRecents => _recents?.showsInSaved ?? false;
  void _recentsChanged() => setState(() {});

  @override
  void initState() {
    super.initState();
    _reload();
    _recents?.addListener(_recentsChanged);
    widget.routes.changes.addListener(_reload);
    _libraryChanges = _database.changes.listen((_) => _pendingReload ??= Timer(const Duration(milliseconds: 300), _reload));
  }

  @override
  void dispose() {
    _libraryChanges?.cancel();
    _pendingReload?.cancel();
    _recents?.removeListener(_recentsChanged);
    widget.routes.changes.removeListener(_reload);
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _reload() {
    _pendingReload?.cancel();
    _pendingReload = null;
    if (!mounted) return;
    setState(() {
      _folders = _database.listFolders();
      _previews = _database.folderPreviews();
      _downloadsFolder = _database.downloadsFolderID();
    });
  }

  void _submitSearch(String text) {
    final query = text.trim();
    if (query.isNotEmpty) widget.routes.openSearch(context, query);
  }

  Future<void> _createFolder() async {
    await createFolderWithPrompt(context, library: _database);
    widget.routes.notifyChanged();
  }

  void _openMenu(BuildContext cardContext, Folder folder) {
    final unfiled = folder.name == '미분류';
    final id = folder.id;
    if (id == null) return;
    final keptWhileFull = unfiled || id == _downloadsFolder;
    showContextMenu(
      cardContext,
      anchor: anchorOf(cardContext),
      child: FolderBentoCard(folder: folder, previews: _previews[id] ?? const [], style: _style(cardContext)),
      actions: [
        ContextMenuAction(
          title: L10n.text('Change Color'),
          symbol: (color) => PaletteSymbol(color: color),
          onSelected: () => widget.routes.changeColor(
            context,
            folder,
            preview: (color) => FolderBentoCard(folder: folder, previews: _previews[id] ?? const [], style: const ArtworkCellStyle(width: 132), color: color),
          ),
        ),
        ContextMenuAction(
          title: L10n.text('Reorder Folders'),
          icon: CupertinoIcons.arrow_up_arrow_down,
          onSelected: () => widget.routes.reorderFolders(context),
        ),
        if (!keptWhileFull) ContextMenuAction(title: L10n.text('Rename Folder'), icon: CupertinoIcons.pencil, onSelected: () => _rename(folder)),
        // Unfiled can be a smart folder like any other.
        ContextMenuAction(title: L10n.text('Smart Folder'), icon: CupertinoIcons.sparkles, onSelected: () => widget.routes.editSmartFolder(context, folder)),
        ContextMenuAction(
          title: L10n.text('Delete Folder'),
          icon: CupertinoIcons.trash,
          destructive: true,
          onSelected: () => SiteFavoritesSync.shared?.isSiteFavoritesFolder(id) ?? false
              ? _explainSyncedFolder()
              : _requestDelete(folder),
        ),
      ],
    );
  }

  void _openRecents(BuildContext context, RecentWorks recents) => Navigator.of(context).push(
    CupertinoPageRoute<void>(
      builder: (_) => RecentWorksPage(recents: recents, routes: widget.routes),
    ),
  );

  void _openRecentsMenu(BuildContext cardContext, RecentWorks recents) => showContextMenu(
    cardContext,
    anchor: anchorOf(cardContext),
    child: RecentWorksFolderCard(recents: recents, style: _style(cardContext)),
    actions: [ContextMenuAction(title: L10n.text('Hide from Saved'), icon: CupertinoIcons.eye_slash, onSelected: () => recents.setShowsInSaved(false))],
  );

  ArtworkCellStyle _style(BuildContext context) {
    final box = context.findRenderObject() as RenderBox?;
    return ArtworkCellStyle(width: box?.size.width ?? 160);
  }

  Future<void> _rename(Folder folder) async {
    final result = await showFolderNamePrompt(context, title: 'Rename Folder', actionTitle: 'Save', initialName: folder.name);
    if (!mounted || result == null || result.name.isEmpty || folder.id == null) return;
    try {
      _database.renameFolder(folder.id!, result.name);
      widget.routes.notifyChanged();
    } on Object catch (error) {
      _showError('$error');
    }
  }

  /// A folder kept in step with a website's favorites category stays while that website is signed in.
  void _explainSyncedFolder() => showCupertinoDialog<void>(
    context: context,
    builder: (context) => TegnalAlertDialog(
      title: Text(L10n.text('Synced with Website Favorites')),
      content: Text(
        L10n.text(
          "This folder holds a favorites category of a website you're signed in to, so it stays while you're signed in. To delete it, sign out of that website or turn off Sync Favorites with Folders in its settings.",
        ),
      ),
      actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('OK')))],
    ),
  );

  /// Every folder answers at once in the same kind of alert: why it stays, or where its works go.
  void _requestDelete(Folder folder) {
    final error = _database.folderDeletionError(folder.id!);
    if (error == null) {
      _confirmDelete(folder);
      return;
    }
    showCupertinoDialog<void>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text("Can't Delete '%@'", [folder.plainName])),
        content: Text(error.errorDescription),
        actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('OK')))],
      ),
    );
  }

  Future<void> _confirmDelete(Folder folder) async {
    final delete = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text("Delete the folder '%@'?", [folder.plainName])),
        content: Text(_deleteMessage(folder)),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    if (delete == true && folder.id != null) _delete(folder.id!);
  }

  /// The default save folder when it is not `folder`: where Unfiled's works go once it is deleted.
  Folder? _landingFolder({required Folder other}) {
    try {
      final landing = _database.defaultSaveFolder();
      return landing.id == other.id || landing.name == '미분류' ? null : landing;
    } on Object {
      return null;
    }
  }

  /// Where the folder's works go: Unfiled, or the default save folder once Unfiled is gone.
  String _deleteMessage(Folder folder) {
    if ((folder.name == '미분류' || folder.id == _downloadsFolder) && folder.workCount == 0) return L10n.text('This folder is empty, so no works move.');
    final landing = _landingFolder(other: folder);
    if (folder.name == '미분류' && landing != null) return L10n.text('Its works move to %@, your Default Save Folder.', [landing.plainName]);
    if (!_folders.any((each) => each.name == '미분류') && landing != null) {
      return L10n.text('Works only in this folder move to %@, your Default Save Folder. Works also in other folders stay there.', [landing.plainName]);
    }
    return L10n.text('Works only in this folder move to Unfiled. Works also in other folders stay there.');
  }

  void _delete(int id) {
    try {
      _database.deleteFolder(id);
    } on Object catch (error) {
      widget.routes.showMessage(context, '$error');
    }
    widget.routes.notifyChanged();
  }

  void _showError(String message) => showCupertinoDialog<void>(
    context: context,
    builder: (context) => TegnalAlertDialog(
      title: Text(L10n.text('Error')),
      content: Text(message),
      actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('OK')))],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final top = rootContentTop(context);
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => _searchFocus.unfocus(),
              child: TuckedSearchScrollView(
                controller: _scroll,
                top: top,
                text: _search,
                focusNode: _searchFocus,
                prompt: L10n.text('Search saved works'),
                onSubmitted: _submitSearch,
                // Reads the signed-in websites' favorites and the synced library again now.
                onRefresh: widget.routes.refresh,
                slivers: [
                  if (_folders.isEmpty && !_showsRecents)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 60),
                        child: ContentUnavailable(
                          icon: CupertinoIcons.folder,
                          title: L10n.text('No Folders'),
                          description: L10n.text('Create a folder to organize your works.'),
                        ),
                      ),
                    )
                  else
                    ArtworkGridSliver(
                      folders: true,
                      itemCount: _folders.length + (_showsRecents ? 1 : 0),
                      preferences: widget.routes.folderGrid,
                      itemBuilder: (context, index, style) {
                        final recents = _recents;
                        if (_showsRecents && recents != null) {
                          if (index == 0) {
                            return Builder(
                              builder: (cardContext) => PressableCard(
                                key: const ValueKey('manga.recentFolder'),
                                onTap: () => _openRecents(context, recents),
                                onLongPress: () => _openRecentsMenu(cardContext, recents),
                                child: RecentWorksFolderCard(recents: recents, style: style),
                              ),
                            );
                          }
                          index -= 1;
                        }
                        final folder = _folders[index];
                        return Builder(
                          builder: (cardContext) => PressableCard(
                            onTap: () => widget.routes.openFolder(context, folder),
                            onLongPress: () => _openMenu(cardContext, folder),
                            child: FolderBentoCard(folder: folder, previews: _previews[folder.id] ?? const [], style: style),
                          ),
                        );
                      },
                    ),
                  SliverToBoxAdapter(child: SizedBox(height: tabBarClearance(context))),
                ],
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: L10n.text('Saved'),
              state: widget.state,
              trailing: ToolbarGroup(
                children: [
                  ToolbarIconButton(label: L10n.text('Create Folder'), icon: CupertinoIcons.folder_badge_plus, size: 24, onPressed: _createFolder),
                  ComicSiteMenu(content: widget.routes.content, grouped: true, addWork: () => widget.routes.addWork(context)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The global rectangle of `context`'s render box.
Rect anchorOf(BuildContext context) {
  final box = context.findRenderObject()! as RenderBox;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// A card that dims slightly while touched, opens on tap and shows its menu on a hold.
class PressableCard extends StatefulWidget {
  const PressableCard({super.key, required this.child, required this.onTap, required this.onLongPress});
  final Widget child;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  State<PressableCard> createState() => PressableCardState();
}

class PressableCardState extends State<PressableCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTapDown: (_) => setState(() => _pressed = true),
    onTapCancel: () => setState(() => _pressed = false),
    onTapUp: (_) => setState(() => _pressed = false),
    onTap: widget.onTap,
    onLongPress: () {
      setState(() => _pressed = false);
      widget.onLongPress();
    },
    child: AnimatedScale(scale: _pressed ? 0.97 : 1, duration: const Duration(milliseconds: 120), child: widget.child),
  );
}

/// `FolderBentoCard`: the folder's color with its four newest covers and a caption.
class FolderBentoCard extends StatelessWidget {
  const FolderBentoCard({super.key, required this.folder, required this.previews, required this.style, this.color});
  final Folder folder;
  final List<Work> previews;
  final ArtworkCellStyle style;

  /// Draws the card in another color, as the color sheet previews it.
  final int? color;

  @override
  Widget build(BuildContext context) => FolderBentoFrame(
    color: color ?? folder.color,
    title: folder.plainName,
    isSmart: folder.isSmart,
    count: folder.workCount,
    style: style,
    cell: (index, text) {
      if (index >= previews.length) return FolderBentoFrame.emptyCell(style, text);
      final work = previews[index];
      final path = work.thumbStatus == 'ready' ? work.thumbPath : null;
      final placeholder = FolderBentoFrame.placeholder(style, text, work.galleryId);
      return FolderBentoFrame.clip(
        style,
        path == null ? placeholder : LocalThumbnail(path: path, revision: '${work.thumbPage ?? 1}', placeholder: placeholder),
      );
    },
  );
}

/// The neutral color the recent folder wears in Saved; it is not a folder the user colors.
const recentFolderColor = 0xFF636366;

/// Recently opened works as a folder card in Saved, with the latest covers.
class RecentWorksFolderCard extends StatelessWidget {
  const RecentWorksFolderCard({super.key, required this.recents, required this.style});
  final RecentWorks recents;
  final ArtworkCellStyle style;

  @override
  Widget build(BuildContext context) {
    final entries = recents.entries.take(4).toList();
    return FolderBentoFrame(
      color: recentFolderColor,
      title: L10n.text('Recent Works'),
      count: recents.entries.length,
      style: style,
      cell: (index, text) {
        if (index >= entries.length) return FolderBentoFrame.emptyCell(style, text);
        final id = entries[index].id;
        final cover = recents.cover(id);
        final placeholder = FolderBentoFrame.placeholder(style, text, id);
        return FolderBentoFrame.clip(style, cover == null ? placeholder : CensorVeiled(Image.memory(cover, fit: BoxFit.cover, gaplessPlayback: true)));
      },
    );
  }
}

/// The corners of a folder card's four previews follow the tile's own: its radius (16) less their
/// inset from its edge (6).
const double folderBentoCellRadius = 10;

/// The folder card of every library: a square tile, a 2×2 preview above the caption, on the
/// folder's color.
class FolderBentoFrame extends StatelessWidget {
  const FolderBentoFrame({
    super.key,
    required this.color,
    required this.title,
    this.isSmart = false,
    required this.count,
    required this.style,
    required this.cell,
    this.detail,
    this.isGlobal = false,
  });
  final int color;
  final String title;
  final bool isSmart;

  /// Shown in the count's place: the server an image folder belongs to, when several are chosen.
  final String? detail;

  /// A folder shown under every website, marked with the globe image mode's global folders wear.
  final bool isGlobal;
  final int count;
  final ArtworkCellStyle style;

  /// The preview at `index`, drawn with the caption's text color.
  final Widget Function(int index, Color text) cell;

  /// White or black text by the background's luminance, as the native card decides.
  static Color textColor(int color) {
    final r = ((color >> 16) & 0xFF) / 255, g = ((color >> 8) & 0xFF) / 255, b = (color & 0xFF) / 255;
    return 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.48 ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
  }

  /// An empty slot when there are fewer than four covers.
  static Widget emptyCell(ArtworkCellStyle style, Color text) => DecoratedBox(
    decoration: ShapeDecoration(
      color: text.withValues(alpha: 0.08),
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(style.radius(folderBentoCellRadius))),
    ),
    child: const SizedBox.expand(),
  );

  /// A cover not available yet: the work's number on a tinted tile.
  static Widget placeholder(ArtworkCellStyle style, Color text, int galleryID) => DecoratedBox(
    decoration: ShapeDecoration(
      color: text.withValues(alpha: 0.14),
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(style.radius(folderBentoCellRadius))),
    ),
    child: Center(
      child: Padding(
        padding: EdgeInsets.all(style.inset(2)),
        child: Text(
          '$galleryID',
          maxLines: 1,
          overflow: TextOverflow.clip,
          softWrap: false,
          style: TegnalType.style(style.fontSize(10), weight: FontWeight.w600, color: text.withValues(alpha: 0.85)),
          textScaler: TextScaler.noScaling,
        ),
      ),
    ),
  );

  static Widget clip(ArtworkCellStyle style, Widget child) => ClipRSuperellipse(
    borderRadius: BorderRadius.circular(style.radius(folderBentoCellRadius)),
    child: SizedBox.expand(child: child),
  );

  /// A pointer (tablet trackpad, mouse) lifts the folder under it, in the card's own shape.
  @override
  Widget build(BuildContext context) => HoverLift(radius: style.radius(16), child: _card(context));

  Widget _card(BuildContext context) {
    final radius = BorderRadius.circular(style.radius(16));
    final shape = RoundedSuperellipseBorder(
      borderRadius: radius,
      side: style.removesPadding ? BorderSide.none : const BorderSide(color: Color(0x26FFFFFF), width: 0.5),
    );
    final inset = style.inset(4);
    final text = textColor(color);
    return Semantics(
      button: true,
      label: '$title${isSmart ? ' ${L10n.text('Smart Folder')}' : ''}${isGlobal ? ', ${L10n.text('Global Folder')}' : ''}, ${detail ?? count}',
      excludeSemantics: true,
      child: AspectRatio(
        // A square tile, the preview taking what the caption leaves of it.
        aspectRatio: 1,
        child: DecoratedBox(
          decoration: ShapeDecoration(
            color: Color(color),
            shape: shape,
            shadows: [BoxShadow(color: const Color(0x1A000000), blurRadius: style.inset(8) * 2, offset: Offset(0, style.inset(3)))],
          ),
          child: ClipRSuperellipse(
            borderRadius: radius,
            child: Column(
              children: [
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.all(style.inset(6)),
                    child: Column(
                      children: [
                        for (final row in [0, 2]) ...[
                          if (row > 0) SizedBox(height: inset),
                          Expanded(
                            child: Row(
                              children: [
                                for (final index in [row, row + 1]) ...[if (index > row) SizedBox(width: inset), Expanded(child: cell(index, text))],
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                FolderCardCaption(title: title, isSmart: isSmart, count: count, color: text, style: style, detail: detail, isGlobal: isGlobal),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `FolderCardCaption`: the name, a smart mark, and the count at the trailing baseline.
class FolderCardCaption extends StatelessWidget {
  const FolderCardCaption({
    super.key,
    required this.title,
    this.isSmart = false,
    required this.count,
    required this.color,
    required this.style,
    this.detail,
    this.isGlobal = false,
  });
  final String title;
  final bool isSmart;
  final int count;
  final Color color;
  final ArtworkCellStyle style;

  /// Shown in the count's place: the server an image folder belongs to, when several are chosen.
  final String? detail;

  /// An image folder shown whichever servers are chosen.
  final bool isGlobal;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final titleStyle = TegnalType.style(style.fontSize(scaler.scale(15), minimum: 10), weight: FontWeight.w700, color: color);
    final trailingStyle = TegnalType.style(style.fontSize(scaler.scale(11), minimum: 9), weight: FontWeight.w600, color: color.withValues(alpha: 0.85));
    return Padding(
      padding: EdgeInsets.fromLTRB(style.inset(10), style.inset(10 / 3), style.inset(10), style.inset(8)),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Flexible(
                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: titleStyle, textScaler: TextScaler.noScaling),
                  ),
                  if (isSmart) ...[SizedBox(width: style.inset(3)), Text('✦', style: titleStyle, textScaler: TextScaler.noScaling)],
                ],
              ),
            ),
            SizedBox(width: style.inset(6)),
            if (isGlobal) ...[
              Icon(CupertinoIcons.globe, size: style.fontSize(scaler.scale(11), minimum: 9), color: color.withValues(alpha: 0.85)),
              SizedBox(width: style.inset(3)),
            ],
            // Right-aligned where the count is. A server's name takes what it needs, up to half the
            // line, so it shares the line with a long folder name rather than vanishing.
            if (detail case final detail?)
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: constraints.maxWidth / 2),
                child: Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: trailingStyle, textScaler: TextScaler.noScaling),
              )
            else
              Text('$count', style: trailingStyle, textScaler: TextScaler.noScaling),
          ],
        ),
      ),
    );
  }
}

/// `ContentUnavailableView`: a large secondary symbol, a title and a description.
class ContentUnavailable extends StatelessWidget {
  const ContentUnavailable({super.key, required this.icon, required this.title, this.description, this.action});
  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 48, color: secondary),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TegnalType.style(22, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
          ),
          if (description != null) ...[
            const SizedBox(height: 8),
            Text(
              description!,
              textAlign: TextAlign.center,
              style: TegnalType.style(15, color: secondary),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    );
  }
}

/// The `.searchable` field under the toolbar: a 42 pt rounded search field.
class LibrarySearchField extends StatelessWidget {
  const LibrarySearchField({super.key, required this.controller, required this.focusNode, required this.prompt, required this.onSubmitted});
  final TextEditingController controller;
  final FocusNode focusNode;
  final String prompt;
  final ValueChanged<String> onSubmitted;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        height: 42,
        decoration: ShapeDecoration(color: TegnalColors.searchFieldFill.resolveFrom(context), shape: const StadiumBorder()),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Icon(CupertinoIcons.search, size: 20, color: secondary),
            const SizedBox(width: 8),
            Expanded(
              child: CupertinoTextField.borderless(
                controller: controller,
                focusNode: focusNode,
                placeholder: prompt,
                placeholderStyle: TegnalType.style(17, color: secondary),
                style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.search,
                padding: EdgeInsets.zero,
                onSubmitted: onSubmitted,
                clearButtonMode: OverlayVisibilityMode.editing,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
