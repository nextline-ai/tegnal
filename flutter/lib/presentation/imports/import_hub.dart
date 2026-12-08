import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/booru/booru_account.dart';
import '../../core/booru/booru_browser.dart' show BooruConnectionMessage;
import '../../core/booru/booru_models.dart';
import '../../core/content/content_environment.dart';
import '../../core/content/manga_urls.dart';
import '../../core/content/site_account.dart';
import '../../core/content/site_favorites_sync.dart';
import '../../core/migration/other_app_file.dart';
import '../../core/support/document_files.dart';
import '../../core/support/app_platform.dart';
import '../../core/support/l10n.dart';
import '../../core/video/video_sources.dart';
import '../../core/video/video_account.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_store.dart';
import '../booru/booru_account_views.dart' show BooruSignInPage;
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../settings/settings_page.dart' show InlineTitleHeader;
import '../settings/site_account_section.dart' show SiteCookieSignInView, SiteSignInView;
import '../settings/website_setup.dart' show showWebsiteConnectionEditor;
import '../video/video_downloads_view.dart' show VideoSignInView;
import '../video/video_kit.dart' show VideoRouter, VideoText;
import 'import_views.dart';
import '../design/layout_metrics.dart';

/// `ImportHub`: viewing mode's way in for an existing library, on onboarding's import page and in the
/// import sheet: another app's file, or a website account's favorites.
class ImportHub extends StatefulWidget {
  const ImportHub({super.key, required this.imports, this.content});
  final ImportContext imports;

  /// The comics websites; without them the website way in is left out.
  final ContentEnvironment? content;

  @override
  State<ImportHub> createState() => _ImportHubState();
}

class _ImportHubState extends State<ImportHub> {
  ContentEnvironment? get _content => widget.content ?? widget.imports.content;

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final content = _content;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _ImportHubArtwork(),
        const SizedBox(height: 24),
        Text(
          L10n.text('Bring Your Library'),
          style: TegnalType.style(34, weight: FontWeight.w700, color: label),
        ),
        const SizedBox(height: 10),
        Text(
          L10n.text('Pick up where you left off. Bring in a backup from the app you used before, or the favorites of your website account.'),
          style: TegnalType.style(17, color: secondary),
        ),
        const SizedBox(height: 24),
        _PressableCard(
          key: const Key('onboarding.appImport'),
          label: L10n.text('Import from Another App'),
          onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => OtherAppFileImportView(imports: widget.imports))),
          child: _ImportChoiceCard(
            icon: CupertinoIcons.square_arrow_down_on_square_fill,
            colors: const [SystemColors.blue, SystemColors.indigo],
            title: 'Import from Another App',
            detail: 'Choose a backup or export. TEGNAL works out whether it holds comics or images and shows what’s inside first.',
            footer: FlowLayout(
              spacing: 6,
              children: [
                for (final format in const ['.db', '.json', '.abbj', '.tachibk', '.html', '.txt']) _FormatChip(format),
              ],
            ),
          ),
        ),
        if (content != null) ...[
          const SizedBox(height: 14),
          _PressableCard(
            key: const Key('onboarding.websiteImport'),
            label: L10n.text('Import from a Website'),
            onTap: () => Navigator.of(context).push(
              CupertinoPageRoute<void>(
                builder: (_) => WebsiteImportView(imports: widget.imports, content: content),
              ),
            ),
            child: _ImportChoiceCard(
              icon: CupertinoIcons.person_crop_circle_badge_checkmark,
              colors: const [SystemColors.orange, SystemColors.pink],
              title: 'Import from a Website',
              detail: 'Sign in to a website and your account’s favorites come in as folders, then stay in step with the website.',
              footer: _ConnectedSitesSummary(imports: widget.imports, content: content),
            ),
          ),
        ],
        const SizedBox(height: 24),
        const _PrivacyNote(),
      ],
    );
  }
}

/// A picture of a library arriving: the import tile in the middle, comics, images and a website around it.
class _ImportHubArtwork extends StatelessWidget {
  const _ImportHubArtwork();

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.of(context).disableAnimations;
    Color resolve(CupertinoDynamicColor color) => color.resolveFrom(context);
    Widget blob(CupertinoDynamicColor color, double size, Offset offset, double alpha) => Transform.translate(
      offset: offset,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(
            colors: [
              resolve(color).withValues(alpha: alpha),
              resolve(color).withValues(alpha: 0),
            ],
          ),
        ),
      ),
    );
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: reduce ? 1 : 0, end: 1),
      duration: const Duration(milliseconds: 900),
      curve: Curves.easeOutBack,
      builder: (context, t, _) {
        final shown = t.clamp(0.0, 1.0);
        Widget around(IconData icon, List<CupertinoDynamicColor> colors, double size, Offset target, double degrees) => Transform.translate(
          offset: target * t,
          child: Transform.rotate(
            angle: degrees * t * 3.14159 / 180,
            child: Opacity(
              opacity: shown,
              child: GradientTile(icon: icon, colors: colors, size: size),
            ),
          ),
        );
        return Container(
          height: 170,
          width: double.infinity,
          clipBehavior: Clip.antiAlias,
          decoration: ShapeDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                resolve(SystemColors.blue).withValues(alpha: 0.16),
                resolve(SystemColors.purple).withValues(alpha: 0.10),
                resolve(SystemColors.orange).withValues(alpha: 0.12),
              ],
            ),
            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(28)),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              blob(SystemColors.blue, 220, const Offset(-90, -30), 0.30),
              blob(SystemColors.pink, 200, const Offset(100, 40), 0.26),
              around(Symbols.bookFill, const [SystemColors.orange, SystemColors.pink], 52, const Offset(-96, -18), -12),
              around(Symbols.photoFill, const [SystemColors.pink, SystemColors.purple], 52, const Offset(96, -22), 10),
              around(Symbols.globe, const [SystemColors.teal, SystemColors.blue], 40, const Offset(62, 46), 8),
              around(CupertinoIcons.doc_fill, const [SystemColors.mint, SystemColors.teal], 40, const Offset(-60, 48), -8),
              Transform.scale(
                scale: 0.85 + 0.15 * t,
                child: const GradientTile(icon: CupertinoIcons.tray_arrow_down_fill, colors: [SystemColors.blue, SystemColors.indigo], size: 84),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A rounded square filled with a gradient and a white symbol, the icon of each way in.
class GradientTile extends StatelessWidget {
  const GradientTile({super.key, required this.icon, required this.colors, this.size = 48});
  final IconData icon;
  final List<CupertinoDynamicColor> colors;
  final double size;

  @override
  Widget build(BuildContext context) {
    final resolved = [for (final color in colors) color.resolveFrom(context)];
    final radius = BorderRadius.circular(size * 0.28);
    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: resolved),
        shape: RoundedSuperellipseBorder(
          borderRadius: radius,
          side: const BorderSide(color: Color(0x40FFFFFF), width: 0.5),
        ),
        shadows: [BoxShadow(color: resolved.last.withValues(alpha: 0.28), blurRadius: size * 0.32, offset: Offset(0, size * 0.08))],
      ),
      child: Icon(icon, size: size * 0.46, color: const Color(0xFFFFFFFF)),
    );
  }
}

/// A card that shrinks a little while pressed.
class _PressableCard extends StatefulWidget {
  const _PressableCard({super.key, required this.label, required this.onTap, required this.child});
  final String label;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_PressableCard> createState() => _PressableCardState();
}

class _PressableCardState extends State<_PressableCard> {
  var _pressed = false;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: widget.label,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapCancel: () => setState(() => _pressed = false),
      onTapUp: (_) => setState(() => _pressed = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _pressed ? 0.97 : 1,
        duration: const Duration(milliseconds: 150),
        child: AnimatedOpacity(opacity: _pressed ? 0.9 : 1, duration: const Duration(milliseconds: 150), child: widget.child),
      ),
    ),
  );
}

/// One way in: its icon, what it does, and a line of detail under it.
class _ImportChoiceCard extends StatelessWidget {
  const _ImportChoiceCard({required this.icon, required this.colors, required this.title, required this.detail, required this.footer});
  final IconData icon;
  final List<CupertinoDynamicColor> colors;
  final String title;
  final String detail;
  final Widget footer;

  @override
  Widget build(BuildContext context) {
    final glow = colors.first.resolveFrom(context);
    return Container(
      width: double.infinity,
      clipBehavior: Clip.antiAlias,
      decoration: ShapeDecoration(
        color: FormColors.row.resolveFrom(context),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(24)),
      ),
      child: Stack(
        children: [
          Positioned(
            left: -100,
            top: -120,
            child: Container(
              width: 280,
              height: 280,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [glow.withValues(alpha: 0.18), glow.withValues(alpha: 0)]),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GradientTile(icon: icon, colors: colors, size: 50),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            L10n.text(title),
                            style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                          ),
                          const SizedBox(height: 4),
                          Text(L10n.text(detail), style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4, left: 8),
                      child: Icon(CupertinoIcons.chevron_right, size: 15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Padding(padding: const EdgeInsets.only(left: 64), child: footer),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// `.tertiarySystemFill` under a file kind.
const _chipFill = CupertinoDynamicColor.withBrightness(color: Color(0x1F767680), darkColor: Color(0x3D767680));

class _FormatChip extends StatelessWidget {
  const _FormatChip(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: ShapeDecoration(color: _chipFill.resolveFrom(context), shape: const StadiumBorder()),
    child: Text(
      text,
      style: TegnalType.style(12, weight: FontWeight.w500, color: TegnalColors.secondaryLabel.resolveFrom(context)).copyWith(fontFamily: 'monospace'),
    ),
  );
}

class _PrivacyNote extends StatelessWidget {
  const _PrivacyNote();

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(CupertinoIcons.lock_fill, size: 14, color: secondary),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(L10n.text('Your password is never kept. Only the sign-in stays, on this device.'), style: TegnalType.style(13, color: secondary)),
        ),
      ],
    );
  }
}

/// The websites connected so far, as small badges, and how many are signed in.
class _ConnectedSitesSummary extends StatelessWidget {
  const _ConnectedSitesSummary({required this.imports, required this.content});
  final ImportContext imports;
  final ContentEnvironment content;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return ListenableBuilder(
      listenable: Listenable.merge([content, imports.booru.store, ?BooruAccountSync.shared, VideoStore.shared, VideoAccount.changes]),
      builder: (context, _) {
        final comics = ComicSites.all;
        final servers = imports.booru.store.servers;
        final videos = VideoStore.shared.sites;
        final names = [...comics, for (final server in servers) server.displayName, for (final site in videos) site.domain];
        final signedIn =
            comics.where((site) => SiteAccount.isSignedInAt(SiteScope.run(site, () => MangaUrls.configuredHost))).length +
            servers.where((server) => BooruAccountSync.shared?.identity(server) != null).length +
            (VideoAccount.isSignedIn && VideoStore.shared.selectedSite != null ? 1 : 0);
        if (names.isEmpty) {
          return Row(
            children: [
              Icon(CupertinoIcons.link, size: 13, color: secondary),
              const SizedBox(width: 4),
              Flexible(
                child: Text(L10n.text('Connect a website, then sign in to it here.'), style: TegnalType.style(12, color: secondary)),
              ),
            ],
          );
        }
        final row = FormColors.row.resolveFrom(context);
        final shown = names.take(4).toList();
        final count = L10n.text('%@ websites connected', ['${names.length}']);
        return Row(
          children: [
            SizedBox(
              width: 26 + 18.0 * (shown.length - 1),
              height: 26,
              child: Stack(
                children: [
                  for (var index = 0; index < shown.length; index++)
                    Positioned(
                      left: 18.0 * index,
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: row, width: 2),
                        ),
                        child: SiteMonogram(
                          name: shown[index],
                          colors: index < comics.length
                              ? const [SystemColors.orange, SystemColors.pink]
                              : index < comics.length + servers.length
                              ? const [SystemColors.pink, SystemColors.purple]
                              : const [SystemColors.red, SystemColors.orange],
                          size: 22,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(signedIn > 0 ? '$count · ${L10n.text('%@ signed in', ['$signedIn'])}' : count, style: TegnalType.style(12, color: secondary)),
            ),
          ],
        );
      },
    );
  }
}

/// A website's first letter in a gradient circle.
class SiteMonogram extends StatelessWidget {
  const SiteMonogram({super.key, required this.name, required this.colors, this.size = 40});
  final String name;
  final List<CupertinoDynamicColor> colors;
  final double size;

  String get _letter {
    var text = name.toLowerCase();
    for (final prefix in const ['https://', 'http://', 'www.']) {
      if (text.startsWith(prefix)) text = text.substring(prefix.length);
    }
    return text.isEmpty ? '?' : text[0].toUpperCase();
  }

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [for (final color in colors) color.resolveFrom(context)]),
    ),
    child: Text(
      _letter,
      style: TegnalType.style(size * 0.44, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
    ),
  );
}

/// A pushed import page: the back button over a scrolling column, on the onboarding's background.
class _ImportPage extends StatelessWidget {
  const _ImportPage({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return ColoredBox(
      color: FormColors.background.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: ListView(
              padding: EdgeInsets.fromLTRB(24, media.padding.top + 76, 24, 32 + media.padding.bottom),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: ReadableWidth.form.value),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
                  ),
                ),
              ],
            ),
          ),
          const Positioned(left: 0, right: 0, top: 0, child: InlineTitleHeader(title: '', elevated: true)),
        ],
      ),
    );
  }
}

/// The title of a pushed import page: its icon, its name and what it does.
class _ImportPageHeader extends StatelessWidget {
  const _ImportPageHeader({required this.icon, required this.colors, required this.title, required this.detail});
  final IconData icon;
  final List<CupertinoDynamicColor> colors;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      GradientTile(icon: icon, colors: colors, size: 64),
      const SizedBox(height: 14),
      Text(
        L10n.text(title),
        style: TegnalType.style(28, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
      ),
      const SizedBox(height: 14),
      Text(L10n.text(detail), style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context))),
    ],
  );
}

Widget _groupTitle(BuildContext context, String title) => Padding(
  padding: const EdgeInsets.only(left: 4, bottom: 8),
  child: Text(
    L10n.text(title).toUpperCase(),
    style: TegnalType.style(13, weight: FontWeight.w600, color: TegnalColors.secondaryLabel.resolveFrom(context)),
  ),
);

Widget _groupCard(BuildContext context, List<Widget> rows, {double inset = 68}) => Container(
  width: double.infinity,
  decoration: ShapeDecoration(
    color: FormColors.row.resolveFrom(context),
    shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(20)),
  ),
  child: Column(
    children: [
      for (var index = 0; index < rows.length; index++) ...[
        if (index > 0)
          Padding(
            padding: EdgeInsets.only(left: inset),
            child: Container(height: 0.5, color: TegnalColors.separator.resolveFrom(context)),
          ),
        rows[index],
      ],
    ],
  ),
);

/// A full-width capsule: tinted when prominent, the bordered fill otherwise.
Widget _capsuleButton(
  BuildContext context, {
  required Key key,
  required IconData icon,
  required String title,
  required VoidCallback? onTap,
  bool prominent = false,
}) {
  final tint = TegnalColors.tint.resolveFrom(context);
  final foreground = prominent ? const Color(0xFFFFFFFF) : tint;
  return Semantics(
    button: true,
    label: title,
    excludeSemantics: true,
    child: GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.4 : 1,
        child: Container(
          height: 50,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          decoration: ShapeDecoration(color: prominent ? tint : _chipFill.resolveFrom(context), shape: const StadiumBorder()),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 19, color: foreground),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(17, color: foreground),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// `OtherAppFileImportView`: one button for every other app's file. What the file holds decides
/// whether it goes to the comics library or the image library, and the matching preview opens
/// before anything is imported.
class OtherAppFileImportView extends StatefulWidget {
  const OtherAppFileImportView({super.key, required this.imports});
  final ImportContext imports;

  @override
  State<OtherAppFileImportView> createState() => _OtherAppFileImportViewState();
}

class _OtherAppFileImportViewState extends State<OtherAppFileImportView> {
  var _reading = false;
  String? _error;

  Future<void> _choose({required bool folder}) async {
    setState(() {
      _reading = true;
      _error = null;
    });
    OtherAppFile? recognized;
    File? picked;
    try {
      if (folder) {
        final chosen = await const DocumentFiles().pickFolder();
        // Let the progress show before the folder is read.
        await Future<void>.delayed(const Duration(milliseconds: 16));
        if (chosen != null) recognized = OtherAppFile.recognizeFolder(Directory(chosen.path));
      } else {
        picked = await const DocumentFiles().openDocument();
        await Future<void>.delayed(const Duration(milliseconds: 16));
        if (picked != null) recognized = OtherAppFile.recognize(picked);
      }
    } on Object catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
    // A viewer's database is read in place later; every other picked copy has been read already.
    if (picked != null && recognized is! OtherAppViewerDatabase) picked.delete().ignore();
    if (!mounted) {
      if (recognized case OtherAppViewerDatabase(:final file)) file.delete().ignore();
      return;
    }
    setState(() => _reading = false);
    if (recognized != null) _open(recognized);
  }

  void _open(OtherAppFile file) {
    final imports = widget.imports;
    Widget comics({OtherAppComics? library, OtherAppViewerDatabase? database}) => OtherAppImportView(
      database: imports.database,
      startCoverQueue: imports.startCoverQueue,
      libraryChanged: imports.libraryChanged,
      inSheet: true,
      library: library?.library,
      viewerDatabase: database == null ? null : (database.kind, database.file),
    );
    final page = switch (file) {
      OtherAppComics() => comics(library: file),
      OtherAppViewerDatabase() => comics(database: file),
      OtherAppImages(:final backup) => AnimeBoxesImportView(booru: imports.booru, inSheet: true, backup: backup),
    };
    Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final orange = SystemColors.orange.resolveFrom(context);
    Widget kind(IconData icon, List<CupertinoDynamicColor> colors, String title, List<String> formats) => Padding(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GradientTile(icon: icon, colors: colors, size: 34),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  L10n.text(title),
                  style: TegnalType.style(15, weight: FontWeight.w600, color: label),
                ),
                const SizedBox(height: 8),
                FlowLayout(spacing: 6, children: [for (final format in formats) _FormatChip(format)]),
              ],
            ),
          ),
        ],
      ),
    );
    return _ImportPage(
      children: [
        const _ImportPageHeader(
          icon: CupertinoIcons.square_arrow_down_on_square_fill,
          colors: [SystemColors.blue, SystemColors.indigo],
          title: 'Import from Another App',
          detail:
              'Choose a file from the app you used before. Whether it holds comics or images, TEGNAL recognizes it and shows what’s inside before importing.',
        ),
        const SizedBox(height: 22),
        _PressableCard(
          key: const Key('otherAppFile.choose'),
          label: L10n.text('Choose File'),
          onTap: () {
            if (!_reading) _choose(folder: false);
          },
          child: CustomPaint(
            foregroundPainter: _DashedBorder(color: tint.withValues(alpha: 0.4), radius: 24),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 16),
              decoration: ShapeDecoration(
                color: FormColors.row.resolveFrom(context),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
              ),
              child: Column(
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: tint.withValues(alpha: 0.12)),
                    child: _reading ? const CupertinoActivityIndicator(radius: 14) : Transform.scale(scale: 1.5, child: DocumentBadgePlus(color: tint)),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    L10n.text(_reading ? 'Reading the File…' : 'Choose File'),
                    style: TegnalType.style(17, weight: FontWeight.w600, color: label),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    L10n.text('Backups, exports, databases and link lists'),
                    textAlign: TextAlign.center,
                    style: TegnalType.style(15, color: secondary),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 22),
        _capsuleButton(
          context,
          key: const Key('otherAppFile.chooseFolder'),
          icon: CupertinoIcons.folder_badge_plus,
          title: L10n.text('Choose Download Folder'),
          onTap: _reading ? null : () => _choose(folder: true),
        ),
        if (_error case final error?) ...[
          const SizedBox(height: 22),
          Container(
            key: const Key('otherAppFile.error'),
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: ShapeDecoration(
              color: orange.withValues(alpha: 0.12),
              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(16)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(CupertinoIcons.exclamationmark_triangle_fill, size: 17, color: orange),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(error, style: TegnalType.style(15, color: orange)),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 22),
        _groupTitle(context, 'Files TEGNAL Recognizes'),
        _groupCard(context, inset: 62, [
          kind(
            Symbols.bookFill,
            const [SystemColors.orange, SystemColors.pink],
            'Other Comics Viewer',
            const ['.db', '.json', '.tachibk', '.html', '.txt', 'user.db', 'data.db'],
          ),
          kind(Symbols.photoFill, const [SystemColors.pink, SystemColors.purple], 'Other Image Viewer', const ['.abbj', '.json', '.db']),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
          child: Text(L10n.text('Works and images already in your library keep their information and folders.'), style: TegnalType.style(13, color: secondary)),
        ),
      ],
    );
  }
}

/// A dashed rounded outline, as a drop zone's.
class _DashedBorder extends CustomPainter {
  _DashedBorder({required this.color, required this.radius});
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final path = Path()..addRRect(RRect.fromRectAndRadius((Offset.zero & size).deflate(0.75), Radius.circular(radius)));
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        canvas.drawPath(metric.extractPath(distance, distance + 7), paint);
        distance += 13;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color || old.radius != radius;
}

/// `WebsiteImportView`: every connected website with its sign-in. Signing in reads the account's
/// favorites and asks how they come in (the app's setup sheet shows over this page); from then on
/// the website and its folders keep the same favorites.
class WebsiteImportView extends StatefulWidget {
  const WebsiteImportView({super.key, required this.imports, required this.content});
  final ImportContext imports;
  final ContentEnvironment content;

  @override
  State<WebsiteImportView> createState() => _WebsiteImportViewState();
}

class _WebsiteImportViewState extends State<WebsiteImportView> {
  void _connect() => showWebsiteConnectionEditor(context, content: widget.content, state: widget.imports.booru.state, booru: widget.imports.booru.store);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.content, widget.imports.booru.store, VideoStore.shared]),
    builder: (context, _) {
      final comics = ComicSites.all;
      final servers = widget.imports.booru.store.servers;
      final videos = VideoStore.shared.sites;
      return KeyedSubtree(
        key: const Key('websiteImport'),
        child: _ImportPage(
          children: [
            const _ImportPageHeader(
              icon: CupertinoIcons.person_crop_circle_badge_checkmark,
              colors: [SystemColors.orange, SystemColors.pink],
              title: 'Import from a Website',
              detail: 'Sign in to a website you use, and the favorites of your account come into the app as folders.',
            ),
            const SizedBox(height: 24),
            const _ImportSteps(),
            const SizedBox(height: 24),
            if (comics.isEmpty && servers.isEmpty && videos.isEmpty)
              _empty(context)
            else ...[
              if (comics.isNotEmpty) ...[
                _groupTitle(context, 'Comics Mode'),
                _groupCard(context, [
                  for (final site in comics) _ComicSiteImportRow(key: ValueKey('websiteImport.site.$site'), site: site, content: widget.content),
                ]),
                const SizedBox(height: 24),
              ],
              if (servers.isNotEmpty) ...[
                _groupTitle(context, 'Image Mode'),
                _groupCard(context, [for (final server in servers) _BooruServerImportRow(key: ValueKey('websiteImport.server.${server.id}'), server: server)]),
                const SizedBox(height: 24),
              ],
              if (videos.isNotEmpty) ...[
                _groupTitle(context, 'Video Mode'),
                _groupCard(context, [for (final site in videos) _VideoSiteImportRow(key: ValueKey('websiteImport.video.${site.id}'), site: site)]),
                const SizedBox(height: 24),
              ],
              _capsuleButton(
                context,
                key: const Key('websiteImport.connect'),
                icon: CupertinoIcons.plus,
                title: L10n.text('Connect Another Website'),
                onTap: _connect,
              ),
            ],
            const SizedBox(height: 24),
            const _PrivacyNote(),
          ],
        ),
      );
    },
  );

  Widget _empty(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(24),
    decoration: ShapeDecoration(
      color: FormColors.row.resolveFrom(context),
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(20)),
    ),
    child: Column(
      children: [
        Icon(CupertinoIcons.globe, size: 34, color: TegnalColors.tint.resolveFrom(context)),
        const SizedBox(height: 14),
        Text(
          L10n.text('No Websites Yet'),
          style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
        ),
        const SizedBox(height: 14),
        Text(
          L10n.text('Connect a comics or image website first, then sign in to it here.'),
          textAlign: TextAlign.center,
          style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context)),
        ),
        const SizedBox(height: 14),
        _capsuleButton(
          context,
          key: const Key('websiteImport.add'),
          icon: CupertinoIcons.plus_circle,
          title: L10n.text('Enter Website Address'),
          onTap: _connect,
          prominent: true,
        ),
      ],
    ),
  );
}

/// Sign in, choose how the favorites come in, and the folders stay in step.
class _ImportSteps extends StatelessWidget {
  const _ImportSteps();

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    Widget step(int number, IconData icon, String title) => Expanded(
      child: Column(
        children: [
          SizedBox(
            width: 54,
            height: 50,
            child: Stack(
              alignment: Alignment.bottomCenter,
              children: [
                Container(
                  width: 46,
                  height: 46,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: tint.withValues(alpha: 0.12)),
                  child: Icon(icon, size: 21, color: tint),
                ),
                Positioned(
                  top: 0,
                  right: 0,
                  child: Container(
                    width: 18,
                    height: 18,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: tint),
                    child: Text(
                      '$number',
                      style: TegnalType.style(11, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            L10n.text(title),
            textAlign: TextAlign.center,
            style: TegnalType.style(12, weight: FontWeight.w500, color: TegnalColors.label.resolveFrom(context)),
          ),
        ],
      ),
    );
    final connector = Padding(
      padding: const EdgeInsets.only(top: 18),
      child: Icon(CupertinoIcons.chevron_right, size: 12, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
    );
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
      decoration: ShapeDecoration(
        color: FormColors.row.resolveFrom(context),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(20)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          step(1, CupertinoIcons.person_crop_circle, 'Sign In'),
          connector,
          step(2, CupertinoIcons.square_list, 'Choose How'),
          connector,
          step(3, CupertinoIcons.folder_fill, 'Folders Stay in Sync'),
        ],
      ),
    );
  }
}

/// One website in the list: its badge, its name, where its account stands, and the next step.
class _WebsiteImportRow extends StatelessWidget {
  const _WebsiteImportRow({required this.name, required this.colors, required this.status, this.statusIcon, this.statusColor, this.action});
  final String name;
  final List<CupertinoDynamicColor> colors;
  final String status;
  final IconData? statusIcon;
  final CupertinoDynamicColor? statusColor;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final color = (statusColor ?? TegnalColors.secondaryLabel).resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
      child: Row(
        children: [
          SiteMonogram(name: name, colors: colors),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    if (statusIcon != null) ...[Icon(statusIcon, size: 12, color: color), const SizedBox(width: 4)],
                    Flexible(
                      child: Text(status, style: TegnalType.style(12, color: color)),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (action != null) ...[const SizedBox(width: 8), action!],
        ],
      ),
    );
  }
}

/// A small capsule for a row's next step.
Widget _rowAction(BuildContext context, {required Key key, required String title, required VoidCallback? onTap, bool busy = false}) {
  if (busy) return const Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: CupertinoActivityIndicator());
  return Semantics(
    button: true,
    label: L10n.text(title),
    excludeSemantics: true,
    child: GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.4 : 1,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: ShapeDecoration(color: TegnalColors.tint.resolveFrom(context), shape: const StadiumBorder()),
          child: Text(
            L10n.text(title),
            style: TegnalType.style(15, weight: FontWeight.w600, color: const Color(0xFFFFFFFF)),
          ),
        ),
      ),
    ),
  );
}

/// A connected comics website: signing in on the website's own page, or with a browser's cookies.
class _ComicSiteImportRow extends StatefulWidget {
  const _ComicSiteImportRow({super.key, required this.site, required this.content});
  final String site;
  final ContentEnvironment content;

  @override
  State<_ComicSiteImportRow> createState() => _ComicSiteImportRowState();
}

class _ComicSiteImportRowState extends State<_ComicSiteImportRow> {
  /// While the website is first read for its sign-in page.
  var _checking = true;
  var _requesting = false;
  var _unread = false;

  T _scoped<T>(T Function() body) => SiteScope.run(widget.site, body);
  String get _host => _scoped(() => MangaUrls.configuredHost);
  bool get _signedIn => SiteAccount.isSignedInAt(_host);
  bool get _refused => SiteAccount.refusesAccess(_host);
  bool get _resolved => _scoped(() => MangaUrls.hasResolvedBackend);

  /// Whether the website keeps favorites for an account at all.
  bool get _keepsFavorites => _scoped(() => !MangaUrls.hasResolvedBackend || MangaUrls.backend.keepsFavorites || MangaUrls.usesAccount);
  bool get _synced => SiteFavoritesSync.shared?.store.state(widget.site) != null;
  bool get _canSignIn => _scoped(() => MangaUrls.signInURL) != null;

  @override
  void initState() {
    super.initState();
    SiteAccount.listeners.add(_changed);
    SiteFavoritesSync.shared?.addListener(_changed);
    _resolve();
  }

  @override
  void dispose() {
    SiteAccount.listeners.remove(_changed);
    SiteFavoritesSync.shared?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// A website added a moment ago names its sign-in page on its own pages.
  Future<void> _resolve() async {
    if (!_resolved) {
      try {
        await _scoped(() => MangaUrls.resolveBackend());
      } on Object {
        // An unreachable website still offers its sign-in, which says why it can't load.
      }
    }
    if (mounted) setState(() => _checking = false);
  }

  Future<void> _signIn() async {
    // A computer has no web view for the website's own page: pasted cookies are its sign-in.
    var cookies = !_canSignIn || !AppPlatform.hasWebView;
    if (!cookies && !_scoped(() => MangaUrls.usesSiteSession)) {
      final choice = await showCupertinoModalPopup<bool>(
        context: context,
        builder: (context) => CupertinoActionSheet(
          actions: [
            CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Sign In to Website'))),
            CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Sign In with Cookies'))),
          ],
          cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
        ),
      );
      if (choice == null || !mounted) return;
      cookies = choice;
    }
    await showAppSheet<void>(
      context,
      builder: (context, controller) =>
          cookies ? SiteCookieSignInView(content: widget.content, site: widget.site) : SiteSignInView(content: widget.content, site: widget.site),
    );
    if (mounted) setState(() {});
  }

  Future<void> _importFavorites() async {
    final sync = SiteFavoritesSync.shared;
    if (sync == null) return;
    setState(() {
      _requesting = true;
      _unread = false;
    });
    await sync.setUp(widget.site, requested: true);
    if (!mounted) return;
    setState(() {
      _unread = sync.offer?.site != widget.site && sync.store.state(widget.site) == null;
      _requesting = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    const colors = [SystemColors.orange, SystemColors.pink];
    final site = widget.site;
    final signedIn = _signedIn;
    if (!_keepsFavorites && !signedIn) return _WebsiteImportRow(name: site, colors: colors, status: L10n.text('No account needed'));
    if (!signedIn) {
      return _WebsiteImportRow(
        name: site,
        colors: colors,
        status: L10n.text('Not Signed In'),
        action: _rowAction(context, key: const Key('websiteImport.signIn'), title: 'Sign In', busy: _checking && !_resolved, onTap: _signIn),
      );
    }
    if (_refused) {
      return _WebsiteImportRow(
        name: site,
        colors: colors,
        status: L10n.text('Signed In, No Access Yet'),
        statusIcon: CupertinoIcons.exclamationmark_circle_fill,
        statusColor: SystemColors.orange,
      );
    }
    if (_synced) {
      return _WebsiteImportRow(
        name: site,
        colors: colors,
        status: L10n.text('Favorites in Sync with Folders'),
        statusIcon: CupertinoIcons.checkmark_circle_fill,
        statusColor: SystemColors.green,
      );
    }
    return _WebsiteImportRow(
      name: site,
      colors: colors,
      status: L10n.text(_unread ? 'Couldn’t read the favorites. Try again later.' : 'Signed In'),
      statusIcon: _unread ? CupertinoIcons.exclamationmark_circle_fill : CupertinoIcons.checkmark_circle_fill,
      statusColor: _unread ? SystemColors.orange : SystemColors.green,
      action: _rowAction(context, key: const Key('websiteImport.importFavorites'), title: 'Import Favorites', busy: _requesting, onTap: _importFavorites),
    );
  }
}

/// A connected image server: signing in on the server's own page.
class _BooruServerImportRow extends StatefulWidget {
  const _BooruServerImportRow({super.key, required this.server});
  final BooruServer server;

  @override
  State<_BooruServerImportRow> createState() => _BooruServerImportRowState();
}

class _BooruServerImportRowState extends State<_BooruServerImportRow> {
  var _requesting = false;
  String? _failure;

  BooruAccountSync? get _sync => BooruAccountSync.shared;

  @override
  void initState() {
    super.initState();
    _sync?.addListener(_changed);
    // An API key saved in the server's settings, or a sign-in kept from the website, counts too.
    unawaited(_sync?.discover(widget.server));
  }

  @override
  void dispose() {
    _sync?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _signIn() async {
    await showAppSheet<void>(context, builder: (context, controller) => BooruSignInPage(server: widget.server));
    // A sign-in page closed by hand may still have signed the account in.
    await _sync?.discover(widget.server, force: true);
    if (mounted) setState(() {});
  }

  Future<void> _importFavorites() async {
    final sync = _sync;
    if (sync == null) return;
    setState(() {
      _requesting = true;
      _failure = null;
    });
    try {
      await sync.setUp(widget.server, requested: true);
    } on Object catch (error) {
      _failure = BooruConnectionMessage.describe(error);
    }
    if (mounted) setState(() => _requesting = false);
  }

  @override
  Widget build(BuildContext context) {
    const colors = [SystemColors.pink, SystemColors.purple];
    final server = widget.server;
    final sync = _sync;
    if (sync?.identity(server) == null) {
      return _WebsiteImportRow(
        name: server.displayName,
        colors: colors,
        status: L10n.text('Not Signed In'),
        // The sign-in is the website's own page in a web view, which a computer doesn't have.
        action: _rowAction(context, key: const Key('websiteImport.signIn'), title: 'Sign In', onTap: sync == null || !AppPlatform.hasWebView ? null : _signIn),
      );
    }
    if (sync?.state(server) != null) {
      return _WebsiteImportRow(
        name: server.displayName,
        colors: colors,
        status: L10n.text('Favorites in Sync with Folders'),
        statusIcon: CupertinoIcons.checkmark_circle_fill,
        statusColor: SystemColors.green,
      );
    }
    final failure = _failure;
    return _WebsiteImportRow(
      name: server.displayName,
      colors: colors,
      status: failure ?? L10n.text('Signed In'),
      statusIcon: failure == null ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.exclamationmark_circle_fill,
      statusColor: failure == null ? SystemColors.green : SystemColors.orange,
      action: _rowAction(context, key: const Key('websiteImport.importFavorites'), title: 'Import Favorites', busy: _requesting, onTap: _importFavorites),
    );
  }
}

/// A connected video website: signing in on its own page, then bringing its account's favorites in.
/// The account belongs to the website being browsed, so signing in to another one chooses it.
class _VideoSiteImportRow extends StatefulWidget {
  const _VideoSiteImportRow({super.key, required this.site});
  final VideoSite site;

  @override
  State<_VideoSiteImportRow> createState() => _VideoSiteImportRowState();
}

class _VideoSiteImportRowState extends State<_VideoSiteImportRow> {
  var _importing = false;
  String? _message;
  var _failed = false;

  bool get _signedIn => VideoStore.shared.selectedSite?.id == widget.site.id && VideoAccount.isSignedIn;

  Future<void> _signIn() async {
    VideoStore.shared.select(widget.site);
    await showAppSheet<void>(context, builder: (context, controller) => const VideoSignInView());
    if (mounted) setState(() {});
  }

  Future<void> _import() async {
    final client = VideoRouter.shared.source;
    if (client is! VideoSiteClient) return;
    setState(() {
      _importing = true;
      _message = null;
      _failed = false;
    });
    try {
      final result = await VideoAccountImport.run(store: VideoStore.shared, folderName: L10n.text('video.account.favoritesFolder'), client: client);
      _message = L10n.text('video.account.imported', ['${result.videos}', '${result.people}']);
    } on Object catch (error) {
      _message = VideoText.message(error is VideoError ? error : VideoError.blocked).detail;
      _failed = true;
    }
    if (mounted) setState(() => _importing = false);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([VideoStore.shared, VideoAccount.changes]),
    builder: (context, _) {
      const colors = [SystemColors.red, SystemColors.orange];
      final name = widget.site.domain;
      if (!_signedIn) {
        return _WebsiteImportRow(
          name: name,
          colors: colors,
          status: L10n.text('Not Signed In'),
          action: _rowAction(context, key: const Key('websiteImport.signIn'), title: 'Sign In', onTap: AppPlatform.hasWebView ? _signIn : null),
        );
      }
      return _WebsiteImportRow(
        name: name,
        colors: colors,
        status: _message ?? L10n.text('Signed In'),
        statusIcon: _failed ? CupertinoIcons.exclamationmark_circle_fill : CupertinoIcons.checkmark_circle_fill,
        statusColor: _failed ? SystemColors.orange : SystemColors.green,
        action: _rowAction(context, key: const Key('websiteImport.importFavorites'), title: 'Import Favorites', busy: _importing, onTap: _import),
      );
    },
  );
}
