import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/booru/booru_models.dart';
import '../../core/booru/booru_store.dart';
import '../../core/content/content_environment.dart';
import '../../core/local_folders/local_folder_images.dart';
import '../../core/local_folders/local_folders.dart';
import '../../core/support/l10n.dart';
import '../booru/booru_common.dart';
import '../design/alert_dialog.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';

/// `ConnectFolderButton`: connects a folder on this device as a site of comics or image mode:
/// the system folder picker, then the folder joins the library's sites and is checked. A folder
/// that can't be read says so in an alert.
abstract final class LocalFolderConnect {
  static Future<void> comics(BuildContext context, ContentEnvironment content) =>
      _connect(context, (location, name) => content.connectComicsFolder(location: location, name: name));

  static Future<void> images(BuildContext context, BooruStore store) =>
      _connect(context, (location, name) => store.connectFolder(location: location, name: name));

  static Future<void> _connect(BuildContext context, Future<Object?> Function(String location, String name) connect) async {
    String? failure;
    try {
      final picked = await LocalFolders.files.pick();
      if (picked == null) return;
      await connect(picked.location, picked.name);
    } on LocalFolderUnreadable catch (error) {
      failure = error.message;
    } on Object {
      failure = const LocalFolderUnreadable().message;
    }
    if (failure == null || !context.mounted) return;
    await showCupertinoDialog<void>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Couldn’t Connect the Folder')),
        content: Text(failure!),
        actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('OK')))],
      ),
    );
  }
}

/// The bordered "Use a Folder on This Device" button and its note under a website setup screen's
/// main button (`WebsiteSetupContent` with a folder kind).
class UseFolderButton extends StatelessWidget {
  const UseFolderButton({super.key, required this.kind, required this.onPressed, this.note = true, this.height = 66});
  final LocalFolderKind kind;
  final VoidCallback onPressed;
  final bool note;
  final double height;

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final label = L10n.text('Use a Folder on This Device');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          label: label,
          excludeSemantics: true,
          child: CupertinoButton(
            key: const Key('setup.connectFolder'),
            padding: EdgeInsets.zero,
            onPressed: onPressed,
            // `.bordered`: a tinted capsule with the tint's label.
            child: Container(
              height: height,
              alignment: Alignment.center,
              decoration: ShapeDecoration(color: tint.withValues(alpha: 0.15), shape: const StadiumBorder()),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.folder, size: 21, color: tint),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      label,
                      style: TegnalType.style(17, weight: FontWeight.w500, color: tint),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (note) ...[
          const SizedBox(height: 8),
          Text(
            L10n.text(
              kind == LocalFolderKind.comics
                  ? 'Comics you already have: each folder of images is read as one work.'
                  : 'Images you already have: browse the folder and the folders inside it.',
            ),
            style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context)),
          ),
        ],
      ],
    );
  }
}

/// `LocalFolderSettingsView`: what a connected folder offers in place of a website's settings: its
/// name, where it is, reading it again and removing it. Removing leaves the files where they are.
class LocalFolderSettingsPage extends StatefulWidget {
  const LocalFolderSettingsPage({super.key, required this.folderID, required this.remove});
  final String folderID;
  final VoidCallback remove;

  static Future<void> push(BuildContext context, {required String folderID, required VoidCallback remove}) => Navigator.of(context).push(
    CupertinoPageRoute<void>(
      builder: (_) => LocalFolderSettingsPage(folderID: folderID, remove: remove),
    ),
  );

  @override
  State<LocalFolderSettingsPage> createState() => _LocalFolderSettingsPageState();
}

class _LocalFolderSettingsPageState extends State<LocalFolderSettingsPage> {
  late final LocalFolder? _folder = LocalFolders.folder(widget.folderID);
  late final _name = TextEditingController(text: _folder?.name ?? '');
  bool? _found;
  int? _works;
  bool _removed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read(refresh: false));
  }

  @override
  void dispose() {
    if (!_removed) LocalFolders.rename(widget.folderID, _name.text);
    _name.dispose();
    super.dispose();
  }

  Future<void> _read({required bool refresh}) async {
    final folder = _folder;
    if (folder == null) return;
    final found = await LocalFolders.files.isReadable(folder.location);
    int? works;
    if (found && folder.kind == LocalFolderKind.comics) {
      try {
        works = (await LocalFolderIndex.shared.comics(folder, refresh: refresh)).length;
      } on Object {
        works = null;
      }
    }
    if (!mounted) return;
    setState(() {
      _found = found;
      _works = works;
    });
  }

  Future<void> _confirmRemoval() async {
    final images = _folder?.kind == LocalFolderKind.images;
    final remove = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Remove this folder from TEGNAL?')),
        message: Text(
          L10n.text(
            images
                ? 'The files in the folder are not deleted. Images you saved from it leave Saved.'
                : 'The files in the folder are not deleted. Works you saved from it stay in Saved but can’t open until you connect the folder again.',
          ),
        ),
        actions: [
          CupertinoActionSheetAction(
            key: const Key('folder.settings.confirmRemove'),
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(L10n.text('Remove Folder')),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (remove != true || !mounted) return;
    _removed = true;
    widget.remove();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final folder = _folder;
    final row = FormColors.listRow.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final name = _name.text.trim();
    return SettingsPage(
      title: name.isEmpty ? L10n.text('Folder') : name,
      children: [
        if (folder?.kind != LocalFolderKind.images) ...[
          FormSection(
            rowColor: row,
            header: Text(L10n.text('Name')),
            children: [
              FormRow(
                child: CupertinoTextField.borderless(
                  key: const Key('folder.settings.name'),
                  controller: _name,
                  padding: EdgeInsets.zero,
                  placeholder: L10n.text('Name'),
                  placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                  style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (value) => LocalFolders.rename(widget.folderID, value),
                ),
              ),
            ],
          ),
          settingsSectionGap,
        ],
        FormSection(
          rowColor: row,
          footer: Text(
            L10n.text(
              'The files stay in this folder; TEGNAL only reads them. Lists read the folder again when you pull to refresh. What you save from a folder stays on this device: it isn’t synced to your other devices.',
            ),
          ),
          children: [
            FormRow(
              child: Row(
                children: [
                  Text(L10n.text('Location')),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      folder == null || _found == false ? L10n.text('Can’t be found') : LocalFolders.files.describe(folder.location),
                      textAlign: TextAlign.end,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TegnalType.style(17, color: secondary),
                    ),
                  ),
                ],
              ),
            ),
            if (_works case final works?) SettingsValueRow(title: L10n.text('Works'), value: '$works'),
            SettingsLinkRow(
              key: const Key('folder.settings.refresh'),
              title: L10n.text('Read Folder Again'),
              icon: CupertinoIcons.arrow_clockwise,
              tinted: true,
              chevron: false,
              onTap: () => unawaited(_read(refresh: true)),
            ),
          ],
        ),
        settingsSectionGap,
        FormSection(
          rowColor: row,
          children: [
            SettingsLinkRow(
              key: const Key('folder.settings.remove'),
              title: L10n.text('Remove Folder'),
              destructive: true,
              tinted: true,
              chevron: false,
              onTap: _confirmRemoval,
            ),
          ],
        ),
      ],
    );
  }
}

/// `LocalFolderTiles`: the folders inside an image folder, as a row of tiles above its images; a
/// tile opens that folder the same way, its own folders on top. [onCount] tells the list how many
/// tiles show, so it leaves out "No Posts" under them.
class LocalFolderTiles extends StatefulWidget {
  const LocalFolderTiles({super.key, required this.booru, required this.server, required this.open, this.pool, this.revision = 0, this.onCount});
  final BooruContext booru;

  /// Opens a folder's list, as a pool's list is pushed.
  final void Function(BuildContext context, BooruPool pool) open;
  final BooruServer server;

  /// The folder list this row sits in, null for the connected folder itself.
  final BooruPool? pool;

  /// Changes when the list is read again, so the row follows.
  final int revision;
  final ValueChanged<int>? onCount;

  @override
  State<LocalFolderTiles> createState() => _LocalFolderTilesState();

  static String summary(LocalImageFolder folder) => switch ((folder.images, folder.folders)) {
    (final images, 0) => L10n.text('%@ images', ['$images']),
    (0, final folders) => L10n.text('%@ folders', ['$folders']),
    (final images, final folders) => L10n.text('%@ images · %@ folders', ['$images', '$folders']),
  };
}

class _LocalFolderTilesState extends State<LocalFolderTiles> {
  List<LocalImageFolder> _folders = const [];
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(LocalFolderTiles old) {
    super.didUpdateWidget(old);
    if (old.revision != widget.revision || old.pool?.id != widget.pool?.id || old.server.id != widget.server.id) unawaited(_load());
  }

  Future<void> _load() async {
    final generation = ++_generation;
    final pool = widget.pool;
    final path = pool == null ? '' : LocalFolderImages.shared.pathOfPool(pool.id);
    if (path == null) return;
    List<LocalImageFolder> folders;
    try {
      folders = await LocalFolderImages.shared.folders(widget.server, path);
    } on Object {
      folders = const [];
    }
    if (!mounted || generation != _generation) return;
    setState(() => _folders = folders);
    widget.onCount?.call(folders.length);
  }

  @override
  Widget build(BuildContext context) {
    if (_folders.isEmpty) return const SizedBox.shrink();
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.pool == null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Icon(CupertinoIcons.folder, size: 17, color: secondary),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      LocalFolders.folderForServer(widget.server)?.name ?? widget.server.displayName,
                      overflow: TextOverflow.ellipsis,
                      style: TegnalType.style(15, weight: FontWeight.w600, color: secondary),
                    ),
                  ),
                ],
              ),
            ),
          SizedBox(
            height: 112 + 4 + 20 + 16,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _folders.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) => _tile(context, _folders[index]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, LocalImageFolder folder) {
    final cover = folder.cover;
    return Semantics(
      button: true,
      label: '${folder.name}, ${LocalFolderTiles.summary(folder)}',
      excludeSemantics: true,
      child: GestureDetector(
        key: Key('folder.tile.${folder.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _open(context, folder),
        child: SizedBox(
          width: 112,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRSuperellipse(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox.square(
                  dimension: 112,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: CupertinoColors.tertiarySystemFill.resolveFrom(context)),
                      if (cover != null)
                        BooruThumbnail(
                          post: BooruPost(
                            serverID: widget.server.id,
                            postID: 0,
                            previewURL: cover,
                            sampleURL: cover,
                            fileURL: cover,
                            width: 0,
                            height: 0,
                            tags: const [],
                            artists: const [],
                            rating: 'g',
                            score: 0,
                            fileExtension: LocalFolders.extension(cover),
                          ),
                          server: widget.server,
                          booru: widget.booru,
                        )
                      else
                        Center(child: Icon(CupertinoIcons.folder_fill, size: 34, color: TegnalColors.tint.resolveFrom(context))),
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: const ShapeDecoration(color: Color(0x73000000), shape: CircleBorder()),
                          child: const Icon(CupertinoIcons.folder_fill, size: 12, color: Color(0xFFFFFFFF)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                folder.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TegnalType.style(13, weight: FontWeight.w500, color: TegnalColors.label.resolveFrom(context)),
              ),
              Text(
                LocalFolderTiles.summary(folder),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TegnalType.style(11, color: TegnalColors.secondaryLabel.resolveFrom(context)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The folder's list, pushed as a pool feed is.
  void _open(BuildContext context, LocalImageFolder folder) =>
      widget.open(context, BooruPool(id: folder.id, name: folder.name, count: folder.images, hasKnownCount: true));
}
