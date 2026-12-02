import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/content/content_environment.dart';
import '../../core/content/paged_catalog_source.dart';
import '../../core/support/l10n.dart';
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../navigation/app_state.dart';
import '../study_mode/study_symbols.dart';

/// `SiteNoticeBanner`: a notice the website pins above its pages; opens it, with a button to
/// connect the website it points to.
class SiteNoticeBanner extends StatelessWidget {
  const SiteNoticeBanner({super.key, required this.notice, required this.content, required this.state});
  final PagedNotice notice;
  final ContentEnvironment content;
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final shape = RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(14));
    return Semantics(
      identifier: 'content.siteNotice',
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => showAppSheet<void>(
          context,
          builder: (context, controller) => SiteNoticeSheet(notice: notice, content: content, state: state, controller: controller),
        ),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: ShapeDecoration(color: tint.withValues(alpha: 0.12), shape: shape),
          child: Row(
            children: [
              SizedBox(
                width: 20,
                child: studySymbol('megaphone', size: 18, color: tint) ?? Icon(CupertinoIcons.speaker_3_fill, size: 18, color: tint),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  notice.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                ),
              ),
              const SizedBox(width: 10),
              Icon(CupertinoIcons.chevron_right, size: 13, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
            ],
          ),
        ),
      ),
    );
  }
}

/// `SiteNoticeSheet`: the notice's title and text, and a button that connects the website it
/// points to as a comics website.
class SiteNoticeSheet extends StatelessWidget {
  const SiteNoticeSheet({super.key, required this.notice, required this.content, required this.state, required this.controller});
  final PagedNotice notice;
  final ContentEnvironment content;
  final AppState state;
  final ScrollController controller;

  void _add(BuildContext context) {
    if (!content.verifySite(notice.link.toString())) return;
    state.mode = AppMode.manga;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final label = L10n.text('Add %@ Now', [notice.host]);
    return ScrollEdgeSheet(
      bar: SheetNavigationBar(
        title: L10n.text('Website Notice'),
        leading: GlassTextButton(label: L10n.text('Close'), onPressed: () => Navigator.of(context).pop()),
      ),
      child: Column(
        children: [
          Expanded(
            child: ListView(
              controller: controller,
              padding: const EdgeInsets.fromLTRB(20, 76 + 20, 20, 20),
              children: [
                Text(notice.title, style: TegnalType.style(20, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context))),
                const SizedBox(height: 14),
                SelectableRegion(
                  selectionControls: cupertinoTextSelectionHandleControls,
                  contextMenuBuilder: (context, state) =>
                      CupertinoAdaptiveTextSelectionToolbar.buttonItems(anchors: state.contextMenuAnchors, buttonItems: state.contextMenuButtonItems),
                  child: Text(notice.text, style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 12 + bottom),
            child: Semantics(
              identifier: 'content.siteNotice.add',
              button: true,
              label: label,
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _add(context),
                child: Container(
                  height: 50,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: ShapeDecoration(color: tint, shape: const StadiumBorder()),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(17, weight: FontWeight.w600, color: const Color(0xFFFFFFFF)),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
