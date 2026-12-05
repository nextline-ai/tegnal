import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/content/comic_text_models.dart';
import '../../core/support/l10n.dart';
import '../booru/censor_settings_view.dart' show LinearProgressBar;
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';

/// Translation settings → Comic Text Recognition (`ComicTextSettingsView`): downloads and deletes the models that read
/// Japanese comic lettering. AI translation of a Japanese work needs them; other languages keep the standard text
/// recognition.
class ComicTextSettingsView extends StatefulWidget {
  const ComicTextSettingsView({super.key});

  @override
  State<ComicTextSettingsView> createState() => _ComicTextSettingsViewState();
}

class _ComicTextSettingsViewState extends State<ComicTextSettingsView> {
  @override
  void initState() {
    super.initState();
    final store = ComicTextModelStore.shared;
    if (store != null && store.offered == null && !store.isBusy) store.loadList();
  }

  static String _size(int bytes) => bytes >= 1 << 20 ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB' : '${(bytes / 1024).round()} KB';

  Future<void> _delete(ComicTextModelStore store) async {
    final remove = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Delete the Comic Text Models?')),
        message: Text(L10n.text('comicText.delete.message')),
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (remove == true) await store.remove();
  }

  @override
  Widget build(BuildContext context) {
    final store = ComicTextModelStore.shared;
    if (store == null) return const SizedBox.shrink();
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final row = FormColors.listRow.resolveFrom(context);
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final listing = store.installed ?? store.offered;
        final installed = store.installed != null;
        return SettingsPage(
          title: L10n.text('Comic Text Recognition'),
          children: [
            FormSection(
              rowColor: row,
              header: Text(L10n.text('Model')),
              footer: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(L10n.text('comicText.settings.footer')),
                  if (listing != null) ...[
                    const SizedBox(height: 4),
                    Text(L10n.text('Made by %@. It runs on this device; images are not sent anywhere.', [listing.credit])),
                    if (Uri.tryParse(listing.source) case final source? when listing.source.isNotEmpty)
                      CupertinoButton(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(0, 28),
                        onPressed: () => launchUrl(source, mode: LaunchMode.externalApplication),
                        child: Text(L10n.text('Model Page'), style: TegnalType.style(13, color: TegnalColors.tint.resolveFrom(context))),
                      ),
                  ],
                ],
              ),
              children: [
                if (listing != null) ...[
                  SettingsValueRow(title: L10n.text('Model'), value: listing.title),
                  SettingsValueRow(title: L10n.text('Size'), value: _size(listing.size)),
                  if (listing.license.isNotEmpty) SettingsValueRow(title: L10n.text('License'), value: listing.license),
                ],
                if (store.phase == ComicTextPhase.downloading || store.phase == ComicTextPhase.installing)
                  FormRow(
                    child: Row(
                      children: [
                        Expanded(
                          child: store.phase == ComicTextPhase.installing
                              ? Text(L10n.text('Preparing the model…'), style: TegnalType.style(15, color: secondary))
                              : ClipRRect(
                                  borderRadius: BorderRadius.circular(2),
                                  child: LinearProgressBar(value: store.progress, color: TegnalColors.tint.resolveFrom(context)),
                                ),
                        ),
                        if (store.phase == ComicTextPhase.downloading)
                          CupertinoButton(padding: const EdgeInsets.only(left: 12), onPressed: store.cancel, child: Text(L10n.text('Cancel'))),
                      ],
                    ),
                  )
                else if (store.phase == ComicTextPhase.loadingList)
                  const FormRow(child: Center(child: CupertinoActivityIndicator()))
                else if (!installed)
                  SettingsLinkRow(
                    key: const ValueKey('comicText.download'),
                    title: L10n.text('Download Model'),
                    icon: CupertinoIcons.arrow_down_circle,
                    tinted: true,
                    chevron: false,
                    onTap: store.isBusy ? null : store.download,
                  )
                else ...[
                  if (store.updateAvailable)
                    SettingsLinkRow(
                      title: L10n.text('Update Model'),
                      icon: CupertinoIcons.arrow_2_circlepath,
                      tinted: true,
                      chevron: false,
                      onTap: store.download,
                    ),
                  SettingsLinkRow(
                    key: const ValueKey('comicText.delete'),
                    title: L10n.text('Delete Model'),
                    destructive: true,
                    chevron: false,
                    onTap: () => _delete(store),
                  ),
                ],
                if (store.phase == ComicTextPhase.failed && store.failure != null)
                  FormRow(
                    child: Text(store.failure!, style: TegnalType.style(13, color: CupertinoColors.systemRed.resolveFrom(context))),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// Shown when AI translation starts (comics in any language, image mode) before the comic text models are here (`ComicTextDownloadPrompt`):
/// it cannot run without them, so this downloads them. Resolves true once they are installed.
Future<bool> showComicTextDownloadPrompt(BuildContext context) async {
  final store = ComicTextModelStore.shared;
  if (store == null) return false;
  if (store.installed != null) return true;
  final installed = await showCupertinoModalPopup<bool>(
    context: context,
    builder: (context) => ComicTextDownloadPrompt(store: store),
  );
  return installed == true || store.installed != null;
}

class ComicTextDownloadPrompt extends StatefulWidget {
  const ComicTextDownloadPrompt({super.key, required this.store});
  final ComicTextModelStore store;

  @override
  State<ComicTextDownloadPrompt> createState() => _ComicTextDownloadPromptState();
}

class _ComicTextDownloadPromptState extends State<ComicTextDownloadPrompt> {
  ComicTextModelStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    if (_store.offered == null && !_store.isBusy) _store.loadList();
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (_store.installed != null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    final tint = TegnalColors.tint.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final busy = store.phase == ComicTextPhase.downloading || store.phase == ComicTextPhase.installing;
    final size = store.offered?.size;
    return PopScope(
      canPop: !busy,
      child: Container(
        decoration: BoxDecoration(
          color: CupertinoColors.systemBackground.resolveFrom(context),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        ),
        padding: EdgeInsets.fromLTRB(24, 8, 24, 16 + MediaQuery.paddingOf(context).bottom),
        child: SafeArea(
          top: false,
          bottom: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 5,
                decoration: BoxDecoration(color: CupertinoColors.systemFill.resolveFrom(context), borderRadius: BorderRadius.circular(3)),
              ),
              const SizedBox(height: 24),
              Icon(CupertinoIcons.viewfinder, size: 44, color: tint),
              const SizedBox(height: 16),
              Text(
                L10n.text('Download the Model for AI Translation'),
                textAlign: TextAlign.center,
                style: TegnalType.style(20, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
              ),
              const SizedBox(height: 8),
              Text(L10n.text('comicText.prompt.body'), textAlign: TextAlign.center, style: TegnalType.style(15, color: secondary)),
              const SizedBox(height: 24),
              if (store.phase == ComicTextPhase.downloading) ...[
                ClipRRect(
                  key: const ValueKey('comicText.prompt.progress'),
                  borderRadius: BorderRadius.circular(2),
                  child: LinearProgressBar(value: store.progress, color: tint),
                ),
                CupertinoButton(onPressed: store.cancel, child: Text(L10n.text('Cancel'))),
              ] else if (store.phase == ComicTextPhase.installing)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(L10n.text('Preparing the model…'), style: TegnalType.style(13, color: secondary)),
                )
              else ...[
                if (store.phase == ComicTextPhase.failed && store.failure != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      store.failure!,
                      textAlign: TextAlign.center,
                      style: TegnalType.style(13, color: CupertinoColors.systemRed.resolveFrom(context)),
                    ),
                  ),
                SizedBox(
                  width: double.infinity,
                  child: CupertinoButton.filled(
                    key: const ValueKey('comicText.prompt.download'),
                    onPressed: store.phase == ComicTextPhase.loadingList ? null : store.download,
                    child: Text(size == null ? L10n.text('Download Model') : L10n.text('Download (%@)', [_ComicTextSettingsViewState._size(size)])),
                  ),
                ),
                CupertinoButton(
                  key: const ValueKey('comicText.prompt.later'),
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text(L10n.text('Not Now')),
                ),
              ],
              if (store.offered case final listing?)
                Text(
                  L10n.text('Made by %@. It runs on this device; images are not sent anywhere.', [listing.credit]),
                  textAlign: TextAlign.center,
                  style: TegnalType.style(11, color: secondary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
