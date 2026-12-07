import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/support/app_platform.dart';
import '../../core/support/l10n.dart';
import '../../core/video/video_account.dart';
import '../../core/video/video_downloads.dart' show VideoDownloadPreferences;
import '../../core/video/video_models.dart';
import '../../core/video/video_store.dart';
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';
import 'video_downloads_view.dart';
import 'video_kit.dart';

/// `VideoSitesView`: the connected video websites, laid out as image mode lists its servers: the one
/// browsed is marked, the slider opens a website's own settings, and a swipe disconnects it.
class VideoSitesView extends StatelessWidget {
  const VideoSitesView({super.key});

  Future<void> _confirmDisconnect(BuildContext context, VideoSite site) async {
    final delete = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Delete Server?')),
        message: Text(L10n.text('video.sites.deleteNote')),
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (delete == true) VideoStore.shared.disconnect(site);
  }

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final tint = TegnalColors.tint.resolveFrom(context);
        final selected = store.selectedSite?.id;
        return SettingsPage(
          title: L10n.text('Website Connection'),
          children: [
            FormSection(
              rowColor: FormColors.listRow.resolveFrom(context),
              footer: Text(L10n.text('video.sites.footer')),
              children: [
                for (final site in store.sites)
                  Dismissible(
                    key: ValueKey('video.site.${site.id}'),
                    direction: DismissDirection.endToStart,
                    confirmDismiss: (_) async {
                      await _confirmDisconnect(context, site);
                      return false;
                    },
                    background: Container(
                      color: SystemColors.red.resolveFrom(context),
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 16),
                      child: Text(L10n.text('Delete'), style: TegnalType.style(17, color: const Color(0xFFFFFFFF))),
                    ),
                    child: FormRow(
                      onTap: () => store.select(site),
                      separatorInset: 48,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        child: Row(
                          children: [
                            Icon(site.id == selected ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle, size: 22, color: tint),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(site.name),
                                  Text(
                                    Uri.tryParse(site.baseURL)?.host ?? site.baseURL,
                                    style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                                  ),
                                ],
                              ),
                            ),
                            Semantics(
                              button: true,
                              label: '${L10n.text('Edit')} ${site.name}',
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => VideoSiteSettingsView(site: site))),
                                child: SizedBox(width: 36, height: 36, child: Icon(CupertinoIcons.slider_horizontal_3, size: 20, color: tint)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                FormRow(
                  onTap: () => VideoRouter.shared.connect?.call(context),
                  child: Row(
                    children: [
                      Icon(CupertinoIcons.plus, size: 22, color: tint),
                      const SizedBox(width: 12),
                      Text(L10n.text('Connect a Website'), style: TegnalType.style(17, color: tint)),
                    ],
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// `VideoSiteSettingsView`: one website's own page: its address, its name and its account.
class VideoSiteSettingsView extends StatefulWidget {
  const VideoSiteSettingsView({super.key, required this.site});
  final VideoSite site;

  @override
  State<VideoSiteSettingsView> createState() => _VideoSiteSettingsViewState();
}

class _VideoSiteSettingsViewState extends State<VideoSiteSettingsView> {
  late final _name = TextEditingController(text: widget.site.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  VideoSite get _site => VideoStore.shared.sites.where((site) => site.id == widget.site.id).firstOrNull ?? widget.site;

  void _rename() => VideoStore.shared.renameSite(_site, _name.text);

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return SettingsPage(
      title: _site.name,
      children: [
        FormSection(
          prominentHeader: true,
          rowColor: row,
          header: Text(L10n.text('Website Address')),
          children: [
            FormRow(
              child: Text(_site.baseURL, style: TegnalType.style(17, color: secondary)),
            ),
          ],
        ),
        const SizedBox(height: 28),
        FormSection(
          prominentHeader: true,
          rowColor: row,
          header: Text(L10n.text('Name')),
          children: [
            FormRow(
              child: Focus(
                onFocusChange: (focused) {
                  if (!focused) _rename();
                },
                child: CupertinoTextField.borderless(
                  controller: _name,
                  padding: EdgeInsets.zero,
                  placeholder: _site.domain,
                  autocorrect: false,
                  style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                  placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                  onSubmitted: (_) => _rename(),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 28),
        // Downloads keep the website's HLS stream, on by default where the plain files are small or refused.
        FormSection(
          rowColor: row,
          footer: Text(L10n.text('video.download.hls.footer')),
          children: [
            SettingsToggleRow(
              key: const ValueKey('video.download.hls'),
              title: L10n.text('video.download.hls'),
              value: VideoDownloadPreferences.downloadsHLS(_site.id, _site.engine),
              onChanged: (value) => setState(() => VideoDownloadPreferences.setDownloadsHLS(value, _site.id)),
            ),
          ],
        ),
        // The account of this website: shown while it is the one browsed, as the sign-in is kept under its address. The
        // sign-in is the website's own page in a web view, which a computer doesn't have.
        if (AppPlatform.hasWebView) ...[
          const SizedBox(height: 28),
          ListenableBuilder(
            listenable: Listenable.merge([VideoStore.shared, VideoAccount.changes]),
            builder: (context, _) => VideoStore.shared.selectedSite?.id == _site.id
                ? VideoAccountSection(site: _site)
                : FormSection(
                    prominentHeader: true,
                    rowColor: row,
                    header: Text(L10n.text('video.account')),
                    footer: Text(L10n.text('video.account.footer')),
                    children: [
                      SettingsLinkRow(title: L10n.text('Sign In to Website'), tinted: true, chevron: false, onTap: () => VideoStore.shared.select(_site)),
                    ],
                  ),
          ),
        ],
      ],
    );
  }
}
