import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/content/comic_text_models.dart';
import '../../core/support/l10n.dart';
import '../booru/censor_settings_view.dart' show LinearProgressBar;
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';

/// Translation settings → Comic Text Recognition (`ComicTextSettingsView`): downloads the models that read Japanese comic
/// lettering, and switches between them and the standard text recognition.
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
        message: Text(L10n.text('Japanese pages are read with the standard text recognition until you download them again.')),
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
              footer: Text(
                L10n.text('Finds each balloon and caption, then reads its lettering whole. Japanese only. The models run on this device; pages are not sent anywhere.'),
              ),
              children: [
                SettingsToggleRow(
                  key: const ValueKey('comicText.enabled'),
                  title: L10n.text('Read Comics with the Comic Models'),
                  help: L10n.text(
                    'Japanese pages are read by models made for comic lettering: vertical balloons, furigana and stylized fonts. Off, the standard text recognition reads them as before. Other languages always use the standard one.',
                  ),
                  value: ComicTextPreferences.enabled(),
                  onChanged: installed ? (value) => setState(() => ComicTextPreferences.setEnabled(value)) : null,
                ),
              ],
            ),
            settingsSectionGap,
            FormSection(
              rowColor: row,
              header: Text(L10n.text('Model')),
              footer: listing == null
                  ? null
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(L10n.text('Made by %@. It runs on this device; images are not sent anywhere.', [listing.credit])),
                        if (Uri.tryParse(listing.source) case final source? when listing.source.isNotEmpty)
                          CupertinoButton(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(0, 28),
                            onPressed: () => launchUrl(source, mode: LaunchMode.externalApplication),
                            child: Text(L10n.text('Model Page'), style: TegnalType.style(13, color: TegnalColors.tint.resolveFrom(context))),
                          ),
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
