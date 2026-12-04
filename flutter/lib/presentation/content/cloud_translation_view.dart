import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/chat/cloud_translation.dart';
import '../../core/support/l10n.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';
import 'reader_models.dart';

/// Translation settings → AI Translation (`CloudTranslationSettingsView`): this week's pages, the tier that sets them, and
/// the reader's own API key.
class CloudTranslationSettingsView extends StatefulWidget {
  const CloudTranslationSettingsView({super.key, required this.translator});
  final CloudTranslator translator;

  /// The settings row's value.
  static String summary(CloudTranslator translator) {
    if (translator.usesOwnKey) return L10n.text('Own API Key');
    final pages = translator.pages;
    if (pages == null) return '';
    if (pages.isUnlimited()) return L10n.text('Unlimited');
    return L10n.text('%@ Pages Left', ['${pages.weeklyLeft}']);
  }

  @override
  State<CloudTranslationSettingsView> createState() => _CloudTranslationSettingsViewState();
}

class _CloudTranslationSettingsViewState extends State<CloudTranslationSettingsView> {
  @override
  void initState() {
    super.initState();
    widget.translator.refresh();
  }

  static String _when(DateTime date) {
    final local = date.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.month}/${local.day} ${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final translator = widget.translator;
    final row = FormColors.listRow.resolveFrom(context);
    return ListenableBuilder(
      listenable: translator,
      builder: (context, _) {
        final pages = translator.pages;
        final tier = translator.status?.tier ?? '';
        return SettingsPage(
          title: L10n.text('AI Translation'),
          children: [
            FormSection(
              rowColor: row,
              header: Text(L10n.text('Pages')),
              footer: Text(L10n.text('cloudTranslation.pages.footer')),
              children: [
                if (translator.usesOwnKey)
                  SettingsValueRow(title: L10n.text('This Week'), value: L10n.text('Own API Key'))
                else if (pages == null)
                  const FormRow(child: Center(child: CupertinoActivityIndicator()))
                else if (pages.isUnlimited() && pages.unlimitedUntil != null) ...[
                  SettingsValueRow(title: L10n.text('This Week'), value: L10n.text('Unlimited')),
                  SettingsValueRow(title: L10n.text('Unlimited Until'), value: _when(pages.unlimitedUntil!)),
                ] else ...[
                  SettingsValueRow(title: L10n.text('This Week'), value: L10n.text('%1\$@ of %2\$@ Pages Left', ['${pages.weeklyLeft}', '${pages.weekly}'])),
                  if (pages.resetsAt case final resets?) SettingsValueRow(title: L10n.text('Refills'), value: _when(resets)),
                ],
                if (tier.isNotEmpty && !translator.usesOwnKey) SettingsValueRow(title: L10n.text('Tier'), value: tier),
              ],
            ),
            const SizedBox(height: 26),
            FormSection(
              rowColor: row,
              footer: Text(L10n.text('cloudTranslation.key.footer')),
              children: [
                SettingsLinkRow(
                  key: const ValueKey('cloudTranslation.key'),
                  title: L10n.text('Your API Key'),
                  value: L10n.text(translator.usesOwnKey ? 'On' : 'Off'),
                  onTap: () async {
                    await Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => CloudTranslationKeyView(keys: translator.key)));
                    if (mounted) setState(() {});
                  },
                ),
              ],
            ),
            const SizedBox(height: 26),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(L10n.text('cloudTranslation.privacy'), style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context))),
            ),
          ],
        );
      },
    );
  }
}

/// The reader's own Anthropic API key, kept in the device's secure storage.
class CloudTranslationKeyView extends StatefulWidget {
  const CloudTranslationKeyView({super.key, required this.keys});
  final CloudTranslationKey keys;

  @override
  State<CloudTranslationKeyView> createState() => _CloudTranslationKeyViewState();
}

class _CloudTranslationKeyViewState extends State<CloudTranslationKeyView> {
  late final _key = TextEditingController(text: widget.keys.apiKey ?? '');
  late final _workspace = TextEditingController(text: widget.keys.workspace ?? '');

  @override
  void initState() {
    super.initState();
    _key.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _key.dispose();
    _workspace.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    final label = TegnalType.style(17, color: TegnalColors.label.resolveFrom(context));
    return SettingsPage(
      title: L10n.text('Your API Key'),
      children: [
        FormSection(
          rowColor: row,
          footer: Text(L10n.text('cloudTranslation.key.help')),
          children: [
            FormRow(
              child: CupertinoTextField.borderless(
                key: const ValueKey('cloudTranslation.key.field'),
                controller: _key,
                placeholder: L10n.text('API Key'),
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                style: label,
                padding: EdgeInsets.zero,
              ),
            ),
            FormRow(
              child: CupertinoTextField.borderless(
                controller: _workspace,
                placeholder: L10n.text('Workspace ID (Optional)'),
                autocorrect: false,
                enableSuggestions: false,
                style: label,
                padding: EdgeInsets.zero,
              ),
            ),
          ],
        ),
        const SizedBox(height: 26),
        FormSection(
          rowColor: row,
          children: [
            SettingsLinkRow(
              key: const ValueKey('cloudTranslation.key.save'),
              title: L10n.text('Save'),
              tinted: true,
              chevron: false,
              onTap: _key.text.trim().isEmpty
                  ? null
                  : () {
                      widget.keys
                        ..apiKey = _key.text
                        ..workspace = _workspace.text;
                      Navigator.of(context).pop();
                    },
            ),
            if (widget.keys.isSet)
              SettingsLinkRow(
                title: L10n.text('Remove Key'),
                destructive: true,
                chevron: false,
                onTap: () {
                  widget.keys
                    ..apiKey = null
                    ..workspace = null;
                  Navigator.of(context).pop();
                },
              ),
          ],
        ),
      ],
    );
  }
}

/// Asked once before AI translation first runs (`CloudTranslationConsent`): the page's text goes to the server and to
/// Claude. Resolves true when the reader agrees (and remembers it).
Future<bool> showCloudTranslationConsent(BuildContext context) async {
  if (CloudTranslationConsent.given) return true;
  final agreed = await showCupertinoModalPopup<bool>(context: context, builder: (context) => const CloudTranslationConsent());
  if (agreed == true) CloudTranslationConsent.given = true;
  return agreed == true;
}

class CloudTranslationConsent extends StatelessWidget {
  const CloudTranslationConsent({super.key});

  static bool get given => ReaderPreferences.defaults.boolean(CloudTranslator.consentKey) ?? false;
  static set given(bool value) => ReaderPreferences.defaults.set(CloudTranslator.consentKey, value);

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Container(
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
            Icon(CupertinoIcons.text_bubble, size: 44, color: tint),
            const SizedBox(height: 16),
            Text(
              L10n.text('AI Translation Uses Claude'),
              textAlign: TextAlign.center,
              style: TegnalType.style(20, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
            ),
            const SizedBox(height: 8),
            Text(
              L10n.text('cloudTranslation.consent.body'),
              textAlign: TextAlign.center,
              style: TegnalType.style(15, color: secondary),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: CupertinoButton.filled(
                key: const ValueKey('cloudTranslation.consent.agree'),
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(L10n.text('Agree and Translate')),
              ),
            ),
            CupertinoButton(
              key: const ValueKey('cloudTranslation.consent.later'),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(L10n.text('Not Now')),
            ),
          ],
        ),
      ),
    );
  }
}

/// A small capsule over the page, like Retry Translation.
class _ReaderTranslationCapsule extends StatelessWidget {
  const _ReaderTranslationCapsule({super.key, required this.icon, required this.label, required this.onPressed, this.small = false});
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool small;

  @override
  Widget build(BuildContext context) {
    const white = Color(0xFFFFFFFF);
    return CupertinoButton(
      padding: EdgeInsets.zero,
      minimumSize: const Size(44, 44),
      onPressed: onPressed,
      child: DecoratedBox(
        decoration: ShapeDecoration(color: Color(small ? 0x99000000 : 0xBF000000), shape: const StadiumBorder()),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: small ? 10 : 12, vertical: small ? 6 : 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: small ? 12 : 14, color: white),
              const SizedBox(width: 6),
              Text(
                label,
                style: TegnalType.style(small ? 12 : 13, weight: FontWeight.w600, color: white),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// On a translated page instead of Retry Translation (a page is translated once): reports the page's shared translation.
class ReaderTranslationReportButton extends StatelessWidget {
  const ReaderTranslationReportButton({super.key, required this.reported, required this.report});
  final bool reported;
  final ValueChanged<CloudTranslationReport> report;

  @override
  Widget build(BuildContext context) => _ReaderTranslationCapsule(
    key: const ValueKey('reader.translation.report'),
    small: true,
    icon: reported ? CupertinoIcons.checkmark : CupertinoIcons.exclamationmark_bubble,
    label: L10n.text(reported ? 'Reported' : 'Report'),
    onPressed: reported
        ? null
        : () async {
            final kind = await showCupertinoModalPopup<CloudTranslationReport>(
              context: context,
              builder: (context) => CupertinoActionSheet(
                actions: [
                  for (final kind in CloudTranslationReport.values)
                    CupertinoActionSheetAction(
                      key: ValueKey('reader.translation.report.${kind.name}'),
                      onPressed: () => Navigator.of(context).pop(kind),
                      child: Text(kind.title),
                    ),
                ],
                cancelButton: CupertinoActionSheetAction(isDefaultAction: true, onPressed: () => Navigator.of(context).pop(), child: Text(L10n.text('Cancel'))),
              ),
            );
            if (kind != null) report(kind);
          },
  );
}

/// While only shared translations show (turned on by itself), a page no one translated offers to translate the rest.
class ReaderTranslationRestButton extends StatelessWidget {
  const ReaderTranslationRestButton({super.key, required this.translate});
  final VoidCallback translate;

  @override
  Widget build(BuildContext context) => _ReaderTranslationCapsule(
    key: const ValueKey('reader.translation.rest'),
    icon: CupertinoIcons.textformat_alt,
    label: L10n.text('Translate This Work'),
    onPressed: translate,
  );
}
