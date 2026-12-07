import 'dart:async';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/censor/censor_detector.dart';
import '../../core/censor/censor_engine.dart';
import '../../core/censor/censor_models.dart';
import '../../core/censor/censor_renderer.dart';
import '../../core/censor/censor_settings.dart';
import '../../core/support/app_platform.dart';
import '../../core/support/l10n.dart';
import '../design/alert_dialog.dart';
import '../design/app_sheet.dart';
import '../design/context_menu.dart';
import '../design/grouped_form.dart';
import '../design/ios_controls.dart';
import '../design/pull_down_menu.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../library/folder_order_view.dart';
import '../navigation/app_header.dart' show ToolbarGroup, ToolbarIconButton;
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';

/// What Censor shows in place of an image (`CensorVeil`): a tiny, blurred copy that shows only colors; a strong blur over any
/// widget; or, for a player drawn outside Flutter that no blur reaches, a dark cover.
class CensorVeil extends StatelessWidget {
  const CensorVeil({super.key, required Uint8List this.image, this.fit = BoxFit.contain}) : child = null, _cover = false;
  const CensorVeil.over(Widget this.child, {super.key}) : image = null, fit = BoxFit.contain, _cover = false;
  const CensorVeil.cover(Widget this.child, {super.key}) : image = null, fit = BoxFit.contain, _cover = true;

  final Uint8List? image;
  final Widget? child;
  final BoxFit fit;
  final bool _cover;

  @override
  Widget build(BuildContext context) {
    if (image case final bytes?) {
      return ClipRect(
        child: ImageFiltered(
          imageFilter: ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6, tileMode: TileMode.clamp),
          child: Image.memory(bytes, fit: fit, cacheWidth: 24, gaplessPlayback: true, filterQuality: FilterQuality.medium),
        ),
      );
    }
    if (_cover) {
      return Stack(
        fit: StackFit.expand,
        children: [
          child!,
          const ColoredBox(
            color: Color(0xFF111111),
            child: Center(child: Icon(CupertinoIcons.eye_slash, size: 40, color: Color(0x99FFFFFF))),
          ),
        ],
      );
    }
    return ClipRect(
      child: ImageFiltered(
        imageFilter: ui.ImageFilter.blur(sigmaX: 48, sigmaY: 48, tileMode: TileMode.clamp),
        child: child,
      ),
    );
  }
}

/// A picture from any mode as grids, cards and covers show it (`CensorVeiled`): the picture itself, or while Censor is on only a
/// strong blur of it (nothing is checked). The blur is drawn in the same frame as the picture, so it never shows uncovered, and the
/// picture keeps its state when Censor is turned on or off. Wrap the picture only, not its placeholder.
class CensorVeiled extends StatelessWidget {
  const CensorVeiled(this.child, {super.key, this.sigma = 32});
  final Widget child;

  /// How hard the picture is blurred; the default leaves only its colors at thumbnail size.
  final double sigma;

  /// Censor is on now.
  static bool get on => CensorState.shared?.enabled ?? false;

  @override
  Widget build(BuildContext context) {
    final state = CensorState.shared;
    if (state == null) return child;
    return ListenableBuilder(
      listenable: state,
      child: child,
      builder: (context, child) => ClipRect(
        clipBehavior: state.enabled ? Clip.hardEdge : Clip.none,
        child: ImageFiltered(
          enabled: state.enabled,
          imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp),
          child: child!,
        ),
      ),
    );
  }
}

/// Rebuilds [builder] whenever Censor is turned on or off, with whether it is on.
class CensorSwitch extends StatelessWidget {
  const CensorSwitch({super.key, required this.builder});
  final Widget Function(BuildContext context, bool censored) builder;

  @override
  Widget build(BuildContext context) {
    final state = CensorState.shared;
    if (state == null) return builder(context, false);
    return ListenableBuilder(listenable: state, builder: (context, _) => builder(context, state.enabled));
  }
}

/// Names, symbols and colors for presets, effects and blocks (`CensorStyle`).
abstract final class CensorStyle {
  static String selectionTitle(String id) => id == CensorPreset.customID ? L10n.text('censor.advanced') : CensorPreset.named(id)?.title ?? id;

  static IconData presetSymbol(String id) => switch (id) {
    'face' => CupertinoIcons.smiley,
    'breasts' => CupertinoIcons.heart,
    'crotch' => CupertinoIcons.circle,
    'penis' => CupertinoIcons.arrow_up,
    'ass' => CupertinoIcons.circle_fill,
    'armpit' => CupertinoIcons.person,
    'feet' => CupertinoIcons.arrow_down_circle,
    _ => CupertinoIcons.square_grid_2x2_fill,
  };

  static IconData effectSymbol(CensorEffect effect) => switch (effect) {
    CensorEffect.mosaic => CupertinoIcons.square_grid_2x2_fill,
    CensorEffect.blur => CupertinoIcons.drop_fill,
    CensorEffect.black => CupertinoIcons.square_fill,
    CensorEffect.band => CupertinoIcons.minus_rectangle_fill,
  };

  static CupertinoDynamicColor effectTint(CensorEffect effect) => switch (effect) {
    CensorEffect.mosaic => SystemColors.orange,
    CensorEffect.blur => SystemColors.blue,
    CensorEffect.black => SystemColors.gray,
    CensorEffect.band => SystemColors.indigo,
  };

  static IconData partSymbol(CensorPart part) => switch (part.id) {
    'eyes' => CupertinoIcons.eye_fill,
    'feet' => CupertinoIcons.hand_raised_fill,
    'head' || 'femaleFace' || 'maleFace' => CupertinoIcons.person_crop_circle_fill,
    'wings' => CupertinoIcons.paperplane_fill,
    _ => switch (part.category) {
      CensorPartCategory.explicit => CupertinoIcons.exclamationmark_triangle_fill,
      CensorPartCategory.body => CupertinoIcons.person_fill,
      CensorPartCategory.pose => CupertinoIcons.person_alt,
      CensorPartCategory.head => CupertinoIcons.paw_solid,
      CensorPartCategory.act => CupertinoIcons.hand_raised_fill,
      CensorPartCategory.other => CupertinoIcons.sparkles,
    },
  };

  static CupertinoDynamicColor categoryTint(CensorPartCategory category) => switch (category) {
    CensorPartCategory.explicit => SystemColors.red,
    CensorPartCategory.body => SystemColors.orange,
    CensorPartCategory.pose => SystemColors.pink,
    CensorPartCategory.head => SystemColors.teal,
    CensorPartCategory.act => SystemColors.purple,
    CensorPartCategory.other => SystemColors.mint,
  };

  /// One line saying what a layer does.
  static String summary(CensorLayer layer) {
    if (!layer.enabled) return L10n.text('settings.value.off');
    final parts = layer.effect == CensorEffect.band ? [layer.effect.title] : [layer.effect.title, layer.effectiveShape.title];
    if (layer.mode == CensorMode.keep) parts.add(CensorMode.keep.title);
    if (layer.overlayText.isNotEmpty) parts.add('“${layer.overlayText}”');
    parts.add(L10n.text('censor.blocks.count', ['${layer.blocks.length}']));
    return parts.join(' · ');
  }

  /// `tertiarySystemFill`, behind switched-off pills and the words field.
  static const fill = CupertinoDynamicColor.withBrightness(color: Color(0x1F767680), darkColor: Color(0x3D767680));
}

/// The Censor row in every mode's Start & Safe Mode page. One setting covers every mode.
class CensorSettingsLink extends StatelessWidget {
  const CensorSettingsLink({super.key, this.rowColor});
  final Color? rowColor;

  @override
  Widget build(BuildContext context) {
    final state = CensorState.shared;
    if (state == null || !AppPlatform.hasCensorModels) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => FormSection(
        rowColor: rowColor ?? FormColors.listRow.resolveFrom(context),
        footer: Text(L10n.text('censor.link.footer')),
        children: [
          SettingsLinkRow(
            key: const Key('censor.settingsLink'),
            title: L10n.text('Censor'),
            icon: CupertinoIcons.square_grid_2x2_fill,
            tile: SystemColors.blue,
            value: state.enabled ? CensorStyle.selectionTitle(state.settings.selection) : L10n.text('settings.value.off'),
            onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => const CensorSettingsView())),
          ),
        ],
      ),
    );
  }
}

// MARK: - Shared reading and writing

Listenable _censorListenable() => Listenable.merge([?CensorState.shared, ?CensorModelStore.shared]);

CensorSettings get _settings => CensorState.shared!.settings;
set _settings(CensorSettings value) => CensorState.shared!.edit(value);

/// Model classes by model id: the listed and installed models, or the published ones before the list loads.
Map<String, List<String>> _classes() => {
  ...CensorPart.publishedClasses,
  for (final listing in CensorModelStore.shared?.models ?? const <CensorModelListing>[]) listing.id: listing.classes,
};

/// Every block some model finds, in catalog order.
List<CensorPart> _availableBlocks() => CensorPart.partsFor({for (final classes in _classes().values) ...classes});

/// A block whose models are not downloaded yet.
bool _waitsForModel(CensorPart part) {
  final installed = {for (final listing in CensorModelStore.shared?.installed ?? const <CensorModelListing>[]) ...listing.classes};
  return !part.classNames.any(installed.contains);
}

String _modelTitle(String id) => CensorModelStore.shared?.models.where((listing) => listing.id == id).firstOrNull?.title ?? id;

String _modelTitles(CensorPart part) => [for (final id in part.models(_classes())) _modelTitle(id)].join(', ');

CensorLayer? _layer(String recipeID, String layerID) => _settings.recipeFor(recipeID).layers.where((layer) => layer.id == layerID).firstOrNull;

/// Puts a changed layer back in its recipe. Keeping parts has no Whole Image; such a layer keeps boxes.
void _updateLayer(String recipeID, CensorLayer layer) {
  final fixed = layer.mode == CensorMode.keep && layer.shape == CensorShape.whole ? layer.copyWith(shape: CensorShape.box) : layer;
  final recipe = _settings.recipeFor(recipeID);
  _settings = _settings.withRecipe(CensorRecipe([for (final one in recipe.layers) one.id == fixed.id ? fixed : one]), recipeID);
}

void _setCustom(List<CensorLayer> layers) => _settings = _settings.copyWith(custom: CensorRecipe(layers));

String _size(int bytes) => bytes >= 1 << 20 ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB' : '${(bytes / 1024).round()} KB';

Color _rowColor(BuildContext context) => FormColors.listRow.resolveFrom(context);

Future<bool> _confirmReplace(BuildContext context, String title) async =>
    await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(title),
        message: Text(L10n.text('censor.preset.copy.message')),
        actions: [
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(L10n.text('censor.preset.copy.replace')),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    ) ==
    true;

void _openBlockPicker(BuildContext context, String recipeID, String layerID) => showAppSheet<void>(
  context,
  builder: (context, controller) => _CensorBlockPicker(recipeID: recipeID, layerID: layerID),
);

// MARK: - Main page

/// Image Mode's censor (`CensorSettingsView`): on or off, a live preview, the presets, Advanced and the detection models.
class CensorSettingsView extends StatefulWidget {
  const CensorSettingsView({super.key, this.sheet = false});

  /// Opened from a chatbot's censor card, in a sheet of its own.
  final bool sheet;

  @override
  State<CensorSettingsView> createState() => _CensorSettingsViewState();
}

class _CensorSettingsViewState extends State<CensorSettingsView> {
  @override
  void initState() {
    super.initState();
    final store = CensorModelStore.shared;
    if (store != null && store.available.isEmpty && !store.isBusy) store.loadList();
  }

  void _push(Widget page) => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => page));

  /// The person opens a character's hold. She learns of it with the next line.
  Future<void> _breakHold(CensorState state) async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('censor.locked.confirm')),
        content: Text(L10n.text('censor.locked.confirmBody')),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('censor.locked.release'))),
        ],
      ),
    );
    if (confirmed == true) state.releaseByPerson();
  }

  @override
  Widget build(BuildContext context) {
    final state = CensorState.shared, store = CensorModelStore.shared;
    if (state == null || store == null) return const SizedBox.shrink();
    final row = (widget.sheet ? FormColors.row : FormColors.listRow).resolveFrom(context);
    return ListenableBuilder(
      listenable: _censorListenable(),
      builder: (context, _) {
        final settings = state.settings;
        final held = state.locked;
        return SettingsPage(
          title: L10n.text('Censor'),
          sheet: widget.sheet,
          trailing: widget.sheet
              ? CupertinoButton(padding: EdgeInsets.zero, onPressed: () => Navigator.of(context).pop(), child: Text(L10n.text('Done')))
              : null,
          children: [
            if (held) ...[
              FormSection(
                rowColor: row,
                footer: Text(L10n.text('censor.locked.footer')),
                children: [
                  SettingsLinkRow(title: L10n.text('censor.locked.title'), icon: CupertinoIcons.lock_fill, chevron: false),
                  SettingsLinkRow(
                    key: const Key('censor.locked.release'),
                    title: L10n.text('censor.locked.release'),
                    destructive: true,
                    chevron: false,
                    onTap: () => _breakHold(state),
                  ),
                ],
              ),
              settingsSectionGap,
            ],
            FormSection(
              rowColor: row,
              footer: Text(L10n.text(store.installed.isEmpty ? 'Download a detection model below to turn this on.' : 'censor.enabled.footer')),
              children: [
                SettingsToggleRow(
                  key: const Key('censor.enabled'),
                  title: L10n.text('Censor Images'),
                  icon: CupertinoIcons.square_grid_2x2_fill,
                  value: settings.enabled,
                  onChanged: held || (store.installed.isEmpty && !settings.enabled) ? null : (value) => state.edit(state.settings.copyWith(enabled: value)),
                ),
              ],
            ),
            settingsSectionGap,
            FormSection(
              rowColor: row,
              footer: Text(L10n.text("Shown on TEGNAL's own illustration. Touch and hold to see it uncovered.")),
              children: const [CensorPreview(height: 260)],
            ),
            if (store.missing.isNotEmpty) ...[settingsSectionGap, _CensorDownloadSection(rowColor: row)],
            settingsSectionGap,
            FormSection(
              rowColor: row,
              header: Text(L10n.text('censor.presets')),
              footer: Text(L10n.text('censor.presets.footer')),
              children: [
                for (final preset in CensorPreset.all)
                  _CensorChoiceRow(
                    key: Key('censor.preset.${preset.id}'),
                    icon: CensorStyle.presetSymbol(preset.id),
                    tint: TegnalColors.tint.resolveFrom(context),
                    title: preset.title,
                    summary: preset.summary,
                    edited: settings.isEdited(preset.id),
                    selected: settings.selection == preset.id,
                    enabled: !held,
                    select: () => state.edit(state.settings.copyWith(selection: preset.id)),
                    open: () => _push(CensorPresetView(presetID: preset.id)),
                  ),
              ],
            ),
            settingsSectionGap,
            FormSection(
              rowColor: row,
              header: Text(L10n.text('censor.advanced')),
              footer: Text(L10n.text('censor.advanced.footer')),
              children: [
                _CensorChoiceRow(
                  key: const Key('censor.preset.custom'),
                  icon: CupertinoIcons.square_stack_3d_up_fill,
                  tint: SystemColors.purple.resolveFrom(context),
                  title: L10n.text('censor.advanced'),
                  summary: L10n.text('censor.layers.count', ['${settings.custom.layers.length}']),
                  edited: false,
                  selected: settings.selection == CensorPreset.customID,
                  enabled: !held,
                  select: () => state.edit(state.settings.copyWith(selection: CensorPreset.customID)),
                  open: () => _push(const CensorRecipeEditor()),
                ),
              ],
            ),
            settingsSectionGap,
            FormSection(
              rowColor: row,
              children: [
                SettingsLinkRow(
                  key: const Key('censor.models'),
                  title: L10n.text('Detection Models'),
                  value: '${store.installed.length}/${store.models.length > store.installed.length ? store.models.length : store.installed.length}',
                  onTap: held ? null : () => _push(const CensorModelsView()),
                ),
              ],
            ),
            if (store.phase == CensorModelPhaseKind.failed && store.failure != null) ...[
              settingsSectionGap,
              FormSection(
                rowColor: row,
                children: [
                  SettingsValueRow(title: store.failure!, value: '', small: true),
                  SettingsLinkRow(title: L10n.text('Try Again'), tinted: true, chevron: false, onTap: store.loadList),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

/// A preset or Advanced: tapping the row chooses it, the button at its end opens its page.
class _CensorChoiceRow extends StatelessWidget implements FormSeparatorInset {
  const _CensorChoiceRow({
    super.key,
    required this.icon,
    required this.tint,
    required this.title,
    required this.summary,
    required this.edited,
    required this.selected,
    this.enabled = true,
    required this.select,
    required this.open,
  });
  final IconData icon;
  final Color tint;
  final String title;
  final String summary;
  final bool edited;
  final bool selected;

  /// Off while a character holds the censor: the row shows the choice but cannot change it.
  final bool enabled;
  final VoidCallback select;
  final VoidCallback open;

  @override
  double get separatorInset => 58;

  @override
  Widget build(BuildContext context) {
    final accent = TegnalColors.tint.resolveFrom(context), orange = SystemColors.orange.resolveFrom(context);
    return FormRow(
      minHeight: 64,
      separatorInset: separatorInset,
      child: IgnorePointer(
        ignoring: !enabled,
        child: Opacity(
          opacity: enabled ? 1 : 0.45,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  selected: selected,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: select,
                    child: Row(
                      children: [
                        SettingsIconTile(icon: icon, tint: tint, size: 30),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(title, style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
                                  ),
                                  if (edited) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                      decoration: ShapeDecoration(color: orange.withValues(alpha: 0.18), shape: const StadiumBorder()),
                                      child: Text(
                                        L10n.text('censor.edited'),
                                        style: TegnalType.style(11, weight: FontWeight.w600, color: orange),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                summary,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Opacity(
                          opacity: selected ? 1 : 0,
                          child: Icon(CupertinoIcons.checkmark_alt, size: 20, color: accent, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Semantics(
                button: true,
                label: L10n.text('censor.details'),
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: open,
                  child: SizedBox(width: 32, height: 44, child: Icon(CupertinoIcons.slider_horizontal_3, size: 20, color: accent)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CensorDownloadSection extends StatelessWidget {
  const _CensorDownloadSection({required this.rowColor});
  final Color rowColor;

  @override
  Widget build(BuildContext context) {
    final store = CensorModelStore.shared!;
    final missing = store.missing;
    return FormSection(
      rowColor: rowColor,
      footer: Text(L10n.text('censor.download.footer')),
      children: [
        SettingsLinkRow(
          key: const Key('censor.downloadAll'),
          title: L10n.text('Download All Models (%@)', [_size(missing.fold(0, (sum, listing) => sum + listing.size))]),
          icon: CupertinoIcons.arrow_down_circle_fill,
          tinted: true,
          chevron: false,
          onTap: store.isBusy ? null : () => store.download(missing),
        ),
        if (store.progressText(_modelTitle) case final progress?) SettingsValueRow(title: progress, value: '', small: true),
      ],
    );
  }
}

// MARK: - Layer fields

/// The layer's blocks as pills (`CensorBlockPills`). In Advanced each has a remove mark and a + pill adds more; on a preset's
/// page the original's blocks show, dimmed while switched off, and a tap switches them.
class _CensorBlockPills extends StatelessWidget {
  const _CensorBlockPills({required this.layer, required this.original, required this.structural, required this.changed, required this.add});
  final CensorLayer layer;
  final CensorLayer? original;
  final bool structural;
  final ValueChanged<List<String>> changed;
  final VoidCallback add;

  @override
  Widget build(BuildContext context) {
    final from = original?.blocks ?? const <String>[];
    final shown = structural ? layer.blocks : [...from, ...layer.blocks.where((id) => !from.contains(id))];
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context), accent = TegnalColors.tint.resolveFrom(context);
    const white = Color(0xFFFFFFFF);
    return FlowLayout(
      spacing: 6,
      children: [
        for (final id in shown)
          if (CensorPart.named(id) case final part?)
            () {
              final on = layer.blocks.contains(id);
              final color = on ? white : secondary;
              return Semantics(
                key: Key('censor.block.$id'),
                button: true,
                label: part.title,
                value: L10n.text(on ? 'settings.value.on' : 'settings.value.off'),
                excludeSemantics: true,
                child: GestureDetector(
                  onTap: () => changed(
                    on
                        ? [
                            for (final block in layer.blocks)
                              if (block != id) block,
                          ]
                        : [...layer.blocks, id],
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: ShapeDecoration(
                      color: on ? CensorStyle.categoryTint(part.category).resolveFrom(context) : CensorStyle.fill.resolveFrom(context),
                      shape: const StadiumBorder(),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(CensorStyle.partSymbol(part), size: 11, color: color, fontWeight: FontWeight.w700),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            part.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TegnalType.style(13, weight: FontWeight.w600, color: color),
                          ),
                        ),
                        if (structural) ...[
                          const SizedBox(width: 4),
                          Icon(CupertinoIcons.xmark, size: 10, color: color.withValues(alpha: 0.7), fontWeight: FontWeight.w700),
                        ],
                        if (on && _waitsForModel(part)) ...[
                          const SizedBox(width: 4),
                          Semantics(
                            label: L10n.text('Model not downloaded'),
                            child: Icon(CupertinoIcons.arrow_down_circle_fill, size: 11, color: color),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            }(),
        if (structural)
          Semantics(
            key: const Key('censor.block.add'),
            button: true,
            label: L10n.text('censor.block.add'),
            excludeSemantics: true,
            child: GestureDetector(
              onTap: add,
              child: CustomPaint(
                painter: _DashedCapsule(accent.withValues(alpha: 0.6)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(CupertinoIcons.plus, size: 13, color: accent, fontWeight: FontWeight.w600),
                      const SizedBox(width: 4),
                      Text(
                        L10n.text('censor.block.add'),
                        style: TegnalType.style(13, weight: FontWeight.w600, color: accent),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// A capsule's dashed outline, as `StrokeStyle(dash: [4, 3])` draws it.
class _DashedCapsule extends CustomPainter {
  const _DashedCapsule(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(0.5);
    final path = Path()..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2)));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final metric in path.computeMetrics()) {
      for (var start = 0.0; start < metric.length; start += 7) {
        canvas.drawPath(metric.extractPath(start, start + 4), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedCapsule oldDelegate) => oldDelegate.color != color;
}

/// A share of the image's longer side, with its value and a slider (`CensorShareRow`).
class _CensorShareRow extends StatelessWidget {
  const _CensorShareRow({super.key, required this.title, required this.value, required this.range, required this.changed});
  final String title;
  final double value;
  final ({double min, double max}) range;
  final ValueChanged<double> changed;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(title, style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
          ),
          Text('${(value * 100).toStringAsFixed(1)}%', style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context))),
        ],
      ),
      const SizedBox(height: 4),
      SizedBox(
        width: double.infinity,
        child: TegnalSlider(
          value: value.clamp(range.min, range.max),
          min: range.min,
          max: range.max,
          label: title,
          // Steps of 0.5 %, as the native slider's `step: 0.005`.
          onChanged: (raw) => changed(((raw / 0.005).round() * 0.005).clamp(range.min, range.max)),
        ),
      ),
    ],
  );
}

/// The areas a layer can choose: no outline (the published models draw none), no Whole Image while keeping.
List<CensorShape> _shapes(CensorLayer layer) => [
  for (final shape in CensorShape.values)
    if (shape != CensorShape.outline && !(layer.mode == CensorMode.keep && shape == CensorShape.whole)) shape,
];

/// A layer's settings as list rows (`CensorLayerFields`): blocks, mode, effect, area, words and fine tuning. Here (a preset's
/// page) the original's blocks can only be switched off and on.
List<Widget> _layerFields(
  BuildContext context, {
  required String recipeID,
  required CensorLayer layer,
  required CensorLayer? original,
  required TextEditingController words,
  required bool finer,
  required VoidCallback toggleFiner,
}) {
  final keep = layer.mode == CensorMode.keep;
  final label = TegnalColors.label.resolveFrom(context);
  void update(CensorLayer changed) => _updateLayer(recipeID, changed);
  final shapes = _shapes(layer);
  return [
    FormRow(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(L10n.text(keep ? 'Parts to Keep' : 'Parts to Cover'), style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context))),
          const SizedBox(height: 8),
          _CensorBlockPills(
            layer: layer,
            original: original,
            structural: false,
            changed: (blocks) => update(layer.copyWith(blocks: blocks)),
            add: () {},
          ),
        ],
      ),
    ),
    SettingsSegmentedRow<CensorMode>(
      key: const Key('censor.mode'),
      options: [for (final mode in CensorMode.values) (mode, mode.title)],
      selected: layer.mode,
      onSelected: (mode) => update(layer.copyWith(mode: mode)),
    ),
    SettingsSegmentedRow<CensorEffect>(
      key: const Key('censor.effect'),
      options: [for (final effect in CensorEffect.values) (effect, effect.title)],
      selected: layer.effect,
      onSelected: (effect) => update(layer.copyWith(effect: effect)),
    ),
    if (layer.effect != CensorEffect.band)
      SettingsSegmentedRow<CensorShape>(
        key: const Key('censor.shape'),
        options: [for (final shape in shapes) (shape, shape.title)],
        selected: shapes.contains(layer.shape) ? layer.shape : CensorShape.box,
        onSelected: (shape) => update(layer.copyWith(shape: shape)),
      ),
    FormRow(
      child: Row(
        children: [
          Text(L10n.text('Repeated Words'), style: TegnalType.style(17, color: label)),
          const SizedBox(width: 12),
          Expanded(
            child: CupertinoTextField.borderless(
              key: const Key('censor.text'),
              controller: words,
              placeholder: L10n.text('censor.text.placeholder'),
              textAlign: TextAlign.right,
              maxLength: CensorSettings.maximumText,
              maxLengthEnforcement: MaxLengthEnforcement.enforced,
              textInputAction: TextInputAction.done,
              style: TegnalType.style(17, color: label),
              onChanged: (text) {
                if (_layer(recipeID, layer.id) case final current?) update(current.copyWith(text: text));
              },
            ),
          ),
        ],
      ),
    ),
    _FineTuningRow(open: finer, toggle: toggleFiner),
    if (finer) ...[
      if (layer.effect.hasStrength)
        FormRow(
          child: _CensorShareRow(
            key: const Key('censor.strength'),
            title: L10n.text('Strength'),
            value: layer.strength,
            range: CensorSettings.strengthRange,
            changed: (value) => update(layer.copyWith(strength: value)),
          ),
        ),
      FormRow(
        child: _CensorShareRow(
          key: const Key('censor.margin'),
          title: L10n.text(keep ? 'Visible Margin' : 'Margin'),
          value: layer.margin,
          range: CensorSettings.marginRange,
          changed: (value) => update(layer.copyWith(margin: value)),
        ),
      ),
      if (layer.overlayText.isNotEmpty && layer.effect != CensorEffect.band)
        FormRow(
          child: _CensorShareRow(
            key: const Key('censor.textSize'),
            title: L10n.text('Word Size'),
            value: layer.textSize,
            range: CensorSettings.textSizeRange,
            changed: (value) => update(layer.copyWith(textSize: value)),
          ),
        ),
    ],
  ];
}

/// `DisclosureGroup`'s label row: the title and a chevron that turns down when open.
class _FineTuningRow extends StatelessWidget {
  const _FineTuningRow({required this.open, required this.toggle, this.small = false});
  final bool open;
  final VoidCallback toggle;

  /// In a card the label is a semibold footnote and the row has no form padding.
  final bool small;

  @override
  Widget build(BuildContext context) {
    final row = Row(
      children: [
        Expanded(
          child: Text(
            L10n.text('Fine Tuning'),
            style: small
                ? TegnalType.style(13, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context))
                : TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
          ),
        ),
        AnimatedRotation(
          turns: open ? 0.25 : 0,
          duration: const Duration(milliseconds: 200),
          child: Icon(CupertinoIcons.chevron_forward, size: small ? 13 : 15, color: TegnalColors.tint.resolveFrom(context), fontWeight: FontWeight.w600),
        ),
      ],
    );
    final semantics = Semantics(button: true, expanded: open, child: row);
    if (small) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: toggle,
        child: SizedBox(height: 28, child: semantics),
      );
    }
    return FormRow(onTap: toggle, child: semantics);
  }
}

/// Text fields for each layer's words, kept while a page is open.
mixin _WordFields<T extends StatefulWidget> on State<T> {
  final _words = <String, TextEditingController>{};
  final _finer = <String>{};

  TextEditingController wordsFor(CensorLayer layer) => _words.putIfAbsent(layer.id, () => TextEditingController(text: layer.text));

  bool finerFor(String id) => _finer.contains(id);
  void toggleFiner(String id) => setState(() => _finer.contains(id) ? _finer.remove(id) : _finer.add(id));

  @override
  void dispose() {
    for (final controller in _words.values) {
      controller.dispose();
    }
    super.dispose();
  }
}

// MARK: - Preset page

/// One preset (`CensorPresetView`): choose it, change each of its layers, or put it back. Its blocks can be switched off and on
/// again; new blocks and layers are added in Advanced.
class CensorPresetView extends StatefulWidget {
  const CensorPresetView({super.key, required this.presetID});
  final String presetID;

  @override
  State<CensorPresetView> createState() => _CensorPresetViewState();
}

class _CensorPresetViewState extends State<CensorPresetView> with _WordFields {
  Future<void> _copy() async {
    if (!await _confirmReplace(context, L10n.text('censor.preset.copy.confirm'))) return;
    final recipe = _settings.recipeFor(widget.presetID);
    _settings = _settings.copyWith(custom: CensorRecipe([for (final layer in recipe.layers) layer.copy()]), selection: CensorPreset.customID);
    if (mounted) unawaited(Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => const CensorRecipeEditor())));
  }

  @override
  Widget build(BuildContext context) {
    final row = _rowColor(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return ListenableBuilder(
      listenable: _censorListenable(),
      builder: (context, _) {
        final preset = CensorPreset.named(widget.presetID);
        final settings = _settings;
        final recipe = settings.recipeFor(widget.presetID);
        final inUse = settings.selection == widget.presetID;
        return SettingsPage(
          title: preset?.title ?? widget.presetID,
          children: [
            FormSection(
              rowColor: row,
              footer: preset == null ? null : Text(preset.summary),
              children: [
                CensorPreview(height: 220, recipeID: widget.presetID),
                if (!inUse)
                  SettingsLinkRow(
                    key: const Key('censor.preset.use'),
                    title: L10n.text('censor.preset.use'),
                    icon: CupertinoIcons.checkmark_circle,
                    tinted: true,
                    chevron: false,
                    onTap: () => _settings = _settings.copyWith(selection: widget.presetID),
                  )
                else
                  FormRow(
                    separatorInset: settingsIconInset,
                    child: Row(
                      children: [
                        SizedBox(width: 24, child: Icon(CupertinoIcons.checkmark_circle_fill, size: 22, color: secondary)),
                        const SizedBox(width: 16),
                        Text(L10n.text('censor.preset.inUse'), style: TegnalType.style(17, color: secondary)),
                      ],
                    ),
                  ),
              ],
            ),
            for (final layer in recipe.layers) ...[
              settingsSectionGap,
              FormSection(
                rowColor: row,
                header: _CensorLayerHeader(layer: layer),
                children: [
                  SettingsToggleRow(
                    key: const Key('censor.layerEnabled'),
                    title: L10n.text('Use This Layer'),
                    value: layer.enabled,
                    onChanged: (enabled) => _updateLayer(widget.presetID, layer.copyWith(enabled: enabled)),
                  ),
                  ..._layerFields(
                    context,
                    recipeID: widget.presetID,
                    layer: layer,
                    original: preset?.recipe.layers.where((one) => one.id == layer.id).firstOrNull,
                    words: wordsFor(layer),
                    finer: finerFor(layer.id),
                    toggleFiner: () => toggleFiner(layer.id),
                  ),
                ],
              ),
            ],
            settingsSectionGap,
            FormSection(
              rowColor: row,
              footer: Text(L10n.text('censor.preset.copy.footer')),
              children: [
                SettingsLinkRow(
                  key: const Key('censor.preset.copy'),
                  title: L10n.text('censor.preset.copy'),
                  icon: CupertinoIcons.square_stack_3d_up,
                  tinted: true,
                  chevron: false,
                  onTap: _copy,
                ),
                if (settings.isEdited(widget.presetID))
                  SettingsLinkRow(
                    key: const Key('censor.preset.restore'),
                    title: L10n.text('censor.preset.restore'),
                    destructive: true,
                    chevron: false,
                    onTap: () {
                      if (preset == null) return;
                      _settings = _settings.withRecipe(preset.recipe, widget.presetID);
                      for (final layer in preset.recipe.layers) {
                        _words[layer.id]?.text = layer.text;
                      }
                    },
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// A layer's effect and name, above its fields.
class _CensorLayerHeader extends StatelessWidget {
  const _CensorLayerHeader({required this.layer});
  final CensorLayer layer;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(CensorStyle.effectSymbol(layer.effect), size: 17, color: CensorStyle.effectTint(layer.effect).resolveFrom(context)),
      const SizedBox(width: 8),
      Expanded(child: Text(layer.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis)),
    ],
  );
}

// MARK: - Block picker

/// Every block some model finds, by group (`CensorBlockPicker`): checked blocks are in the layer.
class _CensorBlockPicker extends StatefulWidget {
  const _CensorBlockPicker({required this.recipeID, required this.layerID});
  final String recipeID;
  final String layerID;

  @override
  State<_CensorBlockPicker> createState() => _CensorBlockPickerState();
}

class _CensorBlockPickerState extends State<_CensorBlockPicker> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _set(CensorLayer layer, List<String> blocks) => _updateLayer(widget.recipeID, layer.copyWith(blocks: blocks));

  @override
  Widget build(BuildContext context) {
    final row = FormColors.row.resolveFrom(context);
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final accent = TegnalColors.tint.resolveFrom(context), orange = SystemColors.orange.resolveFrom(context);
    return ScrollEdgeSheet(
      bar: SheetNavigationBar(
        title: L10n.text('censor.blocks'),
        trailing: GlassTextButton(key: const Key('censor.pick.done'), label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(context).pop()),
      ),
      child: ListenableBuilder(
        listenable: Listenable.merge([_censorListenable(), _query]),
        builder: (context, _) {
          final layer = _layer(widget.recipeID, widget.layerID);
          if (layer == null) return const SizedBox.shrink();
          final query = _query.text.trim().toLowerCase();
          final blocks = [
            for (final part in _availableBlocks())
              if (query.isEmpty || part.title.toLowerCase().contains(query)) part,
          ];
          return ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.only(top: 80, bottom: 32 + MediaQuery.paddingOf(context).bottom),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: QuietSearchField(child: CupertinoSearchTextField(controller: _query, placeholder: L10n.text('Search'))),
              ),
              for (final category in CensorPartCategory.values)
                if (blocks.where((part) => part.category == category).toList() case final group when group.isNotEmpty) ...[
                  FormSection(
                    rowColor: row,
                    header: Row(
                      children: [
                        Expanded(child: Text(category.title)),
                        () {
                          final allOn = group.every((part) => layer.blocks.contains(part.id));
                          return CupertinoButton(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(0, 28),
                            onPressed: () => _set(
                              layer,
                              allOn
                                  ? [
                                      for (final id in layer.blocks)
                                        if (!group.any((part) => part.id == id)) id,
                                    ]
                                  : [
                                      ...layer.blocks,
                                      for (final part in group)
                                        if (!layer.blocks.contains(part.id)) part.id,
                                    ],
                            ),
                            child: Text(L10n.text(allOn ? 'Turn All Off' : 'Turn All On'), style: TegnalType.style(15, color: accent)),
                          );
                        }(),
                      ],
                    ),
                    children: [
                      for (final part in group)
                        () {
                          final on = layer.blocks.contains(part.id);
                          final waits = _waitsForModel(part);
                          final models = _modelTitles(part);
                          return Semantics(
                            key: Key('censor.pick.${part.id}'),
                            button: true,
                            selected: on,
                            child: FormRow(
                              separatorInset: 56,
                              minHeight: 56,
                              onTap: () => _set(
                                layer,
                                on
                                    ? [
                                        for (final id in layer.blocks)
                                          if (id != part.id) id,
                                      ]
                                    : [...layer.blocks, part.id],
                              ),
                              child: Row(
                                children: [
                                  SettingsIconTile(
                                    icon: CensorStyle.partSymbol(part),
                                    tint: CensorStyle.categoryTint(part.category).resolveFrom(context),
                                    size: 28,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(part.title, style: TegnalType.style(17, color: label)),
                                        Text(
                                          waits ? L10n.text('censor.block.needsModel', [models]) : models,
                                          style: TegnalType.style(12, color: waits ? orange : secondary),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Icon(on ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle, size: 24, color: on ? accent : secondary),
                                ],
                              ),
                            ),
                          );
                        }(),
                    ],
                  ),
                  settingsSectionGap,
                ],
            ],
          );
        },
      ),
    );
  }
}

// MARK: - Advanced

/// Advanced (`CensorRecipeEditor`): layers assembled from blocks, like actions in a shortcut. Each card is one layer, drawn over
/// the cards below it.
class CensorRecipeEditor extends StatefulWidget {
  const CensorRecipeEditor({super.key});

  @override
  State<CensorRecipeEditor> createState() => _CensorRecipeEditorState();
}

class _CensorRecipeEditorState extends State<CensorRecipeEditor> with _WordFields {
  static const _recipeID = CensorPreset.customID;

  void _move(String id, int offset) {
    final layers = [..._settings.custom.layers];
    final index = layers.indexWhere((layer) => layer.id == id), target = index + offset;
    if (index < 0 || target < 0 || target >= layers.length) return;
    final moving = layers[index];
    layers[index] = layers[target];
    layers[target] = moving;
    _setCustom(layers);
  }

  void _duplicate(String id) {
    final layers = [..._settings.custom.layers];
    final index = layers.indexWhere((layer) => layer.id == id);
    if (layers.length >= CensorSettings.maximumLayers || index < 0) return;
    layers.insert(index + 1, layers[index].copy().copyWith(kind: null));
    _setCustom(layers);
  }

  void _delete(String id) => _setCustom([
    for (final layer in _settings.custom.layers)
      if (layer.id != id) layer,
  ]);

  void _add() {
    final layer = CensorLayer.make(blocks: const []);
    _setCustom([..._settings.custom.layers, layer]);
    _openBlockPicker(context, _recipeID, layer.id);
  }

  Future<void> _rename(CensorLayer layer) async {
    final name = TextEditingController(text: layer.title);
    final entered = await showCupertinoDialog<String>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('censor.layer.rename')),
        content: CupertinoTextField(controller: name, autofocus: true, placeholder: L10n.text('censor.layer.rename.placeholder')),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context, name.text), child: Text(L10n.text('Save'))),
        ],
      ),
    );
    name.dispose();
    if (entered == null) return;
    if (_layer(_recipeID, layer.id) case final current?) {
      _updateLayer(_recipeID, current.copyWith(title: entered.characters.take(CensorSettings.maximumText).toString()));
    }
  }

  Future<void> _startFrom(CensorPreset preset) async {
    if (!await _confirmReplace(context, L10n.text('censor.advanced.startFrom.confirm'))) return;
    final layers = [for (final layer in _settings.recipeFor(preset.id).layers) layer.copy()];
    _setCustom(layers);
  }

  void _reorder() {
    final layers = _settings.custom.layers;
    showAppSheet<void>(
      context,
      builder: (context, controller) => FolderOrderView<String>(
        title: 'censor.reorder',
        footer: L10n.text('censor.reorder.footer'),
        folders: [for (final layer in layers) (id: layer.id, name: layer.displayTitle)],
        leading: (id) {
          final layer = layers.firstWhere((layer) => layer.id == id);
          return SettingsIconTile(icon: CensorStyle.effectSymbol(layer.effect), tint: CensorStyle.effectTint(layer.effect).resolveFrom(context), size: 26);
        },
        subtitle: (id) => CensorStyle.summary(layers.firstWhere((layer) => layer.id == id)),
        save: (order) {
          final now = _settings.custom.layers;
          _setCustom([
            for (final id in order) ?now.where((layer) => layer.id == id).firstOrNull,
            // A layer added meanwhile stays, at the bottom.
            for (final layer in now)
              if (!order.contains(layer.id)) layer,
          ]);
        },
      ),
    );
  }

  void _menu(BuildContext button) {
    final layers = _settings.custom.layers;
    showActionMenu(
      button,
      anchor: anchorRectOf(button),
      actions: [
        ContextMenuAction(title: L10n.text('censor.reorder'), icon: CupertinoIcons.arrow_up_arrow_down, onSelected: layers.length < 2 ? null : _reorder),
        ContextMenuAction(
          title: L10n.text('censor.advanced.startFrom'),
          icon: CupertinoIcons.square_stack_3d_up,
          children: [for (final preset in CensorPreset.all) ContextMenuAction(title: preset.title, onSelected: () => _startFrom(preset))],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context), accent = TegnalColors.tint.resolveFrom(context);
    return ListenableBuilder(
      listenable: _censorListenable(),
      builder: (context, _) {
        final settings = _settings;
        final layers = settings.custom.layers;
        return SettingsPage(
          title: L10n.text('censor.advanced'),
          trailing: ToolbarGroup(
            children: [
              Builder(
                builder: (button) => ToolbarIconButton(
                  key: const Key('censor.advanced.menu'),
                  label: L10n.text('censor.layer.actions'),
                  icon: CupertinoIcons.ellipsis,
                  onPressed: () => _menu(button),
                ),
              ),
            ],
          ),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const CensorPreview(height: 220, recipeID: CensorPreset.customID, inset: false),
                  const SizedBox(height: 8),
                  if (settings.selection != _recipeID) ...[
                    CupertinoButton(
                      key: const Key('censor.advanced.use'),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      color: accent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(22),
                      onPressed: () => _settings = _settings.copyWith(selection: _recipeID),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(CupertinoIcons.checkmark_circle, size: 18, color: accent),
                          const SizedBox(width: 6),
                          Text(L10n.text('censor.advanced.use'), style: TegnalType.style(17, color: accent)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
                    child: Text(L10n.text('censor.advanced.top'), style: TegnalType.style(12, color: secondary)),
                  ),
                  for (final (index, layer) in layers.indexed) ...[
                    _CensorLayerCard(
                      key: ValueKey(layer.id),
                      layer: layer,
                      number: index + 1,
                      words: wordsFor(layer),
                      finer: finerFor(layer.id),
                      toggleFiner: () => toggleFiner(layer.id),
                      actions: [
                        ContextMenuAction(
                          title: L10n.text('censor.layer.up'),
                          icon: CupertinoIcons.arrow_up,
                          onSelected: index > 0 ? () => _move(layer.id, -1) : null,
                        ),
                        ContextMenuAction(
                          title: L10n.text('censor.layer.down'),
                          icon: CupertinoIcons.arrow_down,
                          onSelected: index < layers.length - 1 ? () => _move(layer.id, 1) : null,
                        ),
                        ContextMenuAction(title: L10n.text('censor.layer.rename'), icon: CupertinoIcons.pencil, onSelected: () => _rename(layer)),
                        ContextMenuAction(
                          title: L10n.text('censor.layer.duplicate'),
                          icon: CupertinoIcons.plus_square_on_square,
                          onSelected: layers.length < CensorSettings.maximumLayers ? () => _duplicate(layer.id) : null,
                        ),
                        ContextMenuAction(title: L10n.text('Delete'), icon: CupertinoIcons.trash, destructive: true, onSelected: () => _delete(layer.id)),
                      ],
                      add: () => _openBlockPicker(context, _recipeID, layer.id),
                    ),
                    if (index < layers.length - 1) Center(child: Container(width: 2, height: 14, color: secondary.withValues(alpha: 0.35))),
                  ],
                  if (layers.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Text(
                        L10n.text('censor.advanced.empty'),
                        textAlign: TextAlign.center,
                        style: TegnalType.style(13, color: secondary),
                      ),
                    ),
                  const SizedBox(height: 16),
                  CupertinoButton.filled(
                    key: const Key('censor.layer.add'),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    borderRadius: BorderRadius.circular(25),
                    onPressed: layers.length >= CensorSettings.maximumLayers ? null : _add,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(CupertinoIcons.plus_circle_fill, size: 20, color: Color(0xFFFFFFFF)),
                        const SizedBox(width: 6),
                        Text(
                          L10n.text('censor.layer.add'),
                          style: TegnalType.style(17, weight: FontWeight.w600, color: const Color(0xFFFFFFFF)),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    L10n.text('censor.advanced.bottom'),
                    textAlign: TextAlign.center,
                    style: TegnalType.style(12, color: secondary),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// One layer in Advanced, shaped like an action in a shortcut (`CensorLayerCard`): a colored header with its effect, its blocks
/// as pills, and its settings as tokens.
class _CensorLayerCard extends StatelessWidget {
  const _CensorLayerCard({
    super.key,
    required this.layer,
    required this.number,
    required this.words,
    required this.finer,
    required this.toggleFiner,
    required this.actions,
    required this.add,
  });
  final CensorLayer layer;
  final int number;
  final TextEditingController words;
  final bool finer;
  final VoidCallback toggleFiner;
  final List<ContextMenuAction> actions;
  final VoidCallback add;

  void _update(CensorLayer changed) => _updateLayer(CensorPreset.customID, changed);

  @override
  Widget build(BuildContext context) {
    final keep = layer.mode == CensorMode.keep;
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final tint = CensorStyle.effectTint(layer.effect).resolveFrom(context);
    final accent = TegnalColors.tint.resolveFrom(context);
    final shapes = _shapes(layer);
    return Semantics(
      key: const Key('censor.layerCard'),
      container: true,
      child: Opacity(
        opacity: layer.enabled ? 1 : 0.55,
        child: Container(
          decoration: ShapeDecoration(
            color: FormColors.listRow.resolveFrom(context),
            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(16)),
          ),
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 14,
                bottom: 14,
                child: Container(
                  width: 4,
                  decoration: BoxDecoration(color: tint, borderRadius: BorderRadius.circular(2)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 30,
                          height: 30,
                          decoration: ShapeDecoration(
                            color: tint,
                            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          child: Icon(CensorStyle.effectSymbol(layer.effect), size: 15, color: const Color(0xFFFFFFFF), fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                layer.displayTitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TegnalType.style(15, weight: FontWeight.w600, color: label),
                              ),
                              Text(L10n.text('censor.layer.number', ['$number']), style: TegnalType.style(12, color: secondary)),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Semantics(
                          key: const Key('censor.layerEnabled'),
                          label: layer.displayTitle,
                          child: TegnalSwitch(
                            value: layer.enabled,
                            onChanged: (value) => _update(layer.copyWith(enabled: value)),
                          ),
                        ),
                        Builder(
                          builder: (button) => Semantics(
                            key: const Key('censor.layer.menu'),
                            button: true,
                            label: L10n.text('censor.layer.actions'),
                            excludeSemantics: true,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => showActionMenu(button, anchor: anchorRectOf(button), actions: actions),
                              child: SizedBox(
                                width: 36,
                                height: 32,
                                child: Icon(CupertinoIcons.ellipsis, size: 20, color: accent, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        _CensorToken<CensorMode>(
                          key: const Key('censor.mode'),
                          title: layer.mode.title,
                          tint: accent,
                          options: [for (final mode in CensorMode.values) (mode, mode.title)],
                          selected: layer.mode,
                          onSelected: (mode) => _update(layer.copyWith(mode: mode)),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(L10n.text(keep ? 'censor.sentence.keep' : 'censor.sentence.cover'), style: TegnalType.style(13, color: secondary)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _CensorBlockPills(
                      layer: layer,
                      original: null,
                      structural: true,
                      changed: (blocks) => _update(layer.copyWith(blocks: blocks)),
                      add: add,
                    ),
                    const SizedBox(height: 12),
                    FlowLayout(
                      spacing: 6,
                      children: [
                        _CensorToken<CensorEffect>(
                          key: const Key('censor.effect'),
                          title: layer.effect.title,
                          tint: tint,
                          options: [for (final effect in CensorEffect.values) (effect, effect.title)],
                          selected: layer.effect,
                          onSelected: (effect) => _update(layer.copyWith(effect: effect)),
                        ),
                        if (layer.effect != CensorEffect.band)
                          _CensorToken<CensorShape>(
                            key: const Key('censor.shape'),
                            title: layer.effectiveShape.title,
                            tint: null,
                            options: [for (final shape in shapes) (shape, shape.title)],
                            selected: layer.effectiveShape,
                            onSelected: (shape) => _update(layer.copyWith(shape: shape)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(color: CensorStyle.fill.resolveFrom(context), borderRadius: BorderRadius.circular(8)),
                      child: Row(
                        children: [
                          Icon(CupertinoIcons.textformat, size: 17, color: secondary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: CupertinoTextField.borderless(
                              key: const Key('censor.text'),
                              controller: words,
                              padding: EdgeInsets.zero,
                              placeholder: L10n.text('censor.text.card'),
                              maxLength: CensorSettings.maximumText,
                              maxLengthEnforcement: MaxLengthEnforcement.enforced,
                              textInputAction: TextInputAction.done,
                              style: TegnalType.style(13, color: label),
                              placeholderStyle: TegnalType.style(13, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                              onChanged: (text) {
                                if (_layer(CensorPreset.customID, layer.id) case final current?) _update(current.copyWith(text: text));
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _FineTuningRow(open: finer, toggle: toggleFiner, small: true),
                    if (finer) ...[
                      const SizedBox(height: 6),
                      if (layer.effect.hasStrength) ...[
                        _CensorShareRow(
                          key: const Key('censor.strength'),
                          title: L10n.text('Strength'),
                          value: layer.strength,
                          range: CensorSettings.strengthRange,
                          changed: (value) => _update(layer.copyWith(strength: value)),
                        ),
                        const SizedBox(height: 8),
                      ],
                      _CensorShareRow(
                        key: const Key('censor.margin'),
                        title: L10n.text(keep ? 'Visible Margin' : 'Margin'),
                        value: layer.margin,
                        range: CensorSettings.marginRange,
                        changed: (value) => _update(layer.copyWith(margin: value)),
                      ),
                      if (layer.overlayText.isNotEmpty && layer.effect != CensorEffect.band) ...[
                        const SizedBox(height: 8),
                        _CensorShareRow(
                          key: const Key('censor.textSize'),
                          title: L10n.text('Word Size'),
                          value: layer.textSize,
                          range: CensorSettings.textSizeRange,
                          changed: (value) => _update(layer.copyWith(textSize: value)),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// An inline parameter, as in a shortcut action (`CensorToken`): a tinted pill that opens a pull-down menu. No tint draws it gray
/// with label-colored text.
class _CensorToken<T> extends StatelessWidget {
  const _CensorToken({super.key, required this.title, required this.tint, required this.options, required this.selected, required this.onSelected});
  final String title;
  final Color? tint;
  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final foreground = tint ?? TegnalColors.label.resolveFrom(context);
    final background = (tint ?? SystemColors.gray.resolveFrom(context)).withValues(alpha: 0.15);
    return Semantics(
      button: true,
      label: title,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () async {
          final picked = await showPullDownMenu<T>(
            context,
            anchor: anchorRectOf(context),
            items: [for (final (value, name) in options) PullDownMenuItem(value: value, title: name, checked: value == selected)],
          );
          if (picked != null && picked != selected) onSelected(picked);
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: ShapeDecoration(color: background, shape: const StadiumBorder()),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: TegnalType.style(13, weight: FontWeight.w600, color: foreground),
              ),
              const SizedBox(width: 3),
              Icon(CupertinoIcons.chevron_up_chevron_down, size: 9, color: foreground, fontWeight: FontWeight.w700),
            ],
          ),
        ),
      ),
    );
  }
}

// MARK: - Models

/// The detection models (`CensorModelsView`): what each finds, and download, update or delete.
class CensorModelsView extends StatefulWidget {
  const CensorModelsView({super.key});

  @override
  State<CensorModelsView> createState() => _CensorModelsViewState();
}

class _CensorModelsViewState extends State<CensorModelsView> {
  @override
  void initState() {
    super.initState();
    final store = CensorModelStore.shared;
    if (store != null && store.available.isEmpty && !store.isBusy) store.loadList();
  }

  Future<void> _delete(CensorModelListing listing) async {
    final store = CensorModelStore.shared!;
    final remove = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Delete the Detection Model?')),
        message: Text(
          L10n.text(
            store.installed.length > 1
                ? 'The other models keep checking images; parts only this model finds are no longer covered.'
                : 'Censor turns off until you download a model again.',
          ),
        ),
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (remove == true) await store.remove(listing);
  }

  @override
  Widget build(BuildContext context) {
    final row = _rowColor(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return ListenableBuilder(
      listenable: _censorListenable(),
      builder: (context, _) {
        final store = CensorModelStore.shared!;
        return SettingsPage(
          title: L10n.text('Detection Models'),
          children: [
            if (store.missing.isNotEmpty) ...[_CensorDownloadSection(rowColor: row), settingsSectionGap],
            for (final listing in store.models) ...[
              () {
                final installed = store.installedCopy(listing) != null;
                final blocks = [for (final part in CensorPart.partsFor(listing.classes.toSet())) part.title];
                final working =
                    store.phaseModel == listing.id && (store.phase == CensorModelPhaseKind.downloading || store.phase == CensorModelPhaseKind.installing);
                return FormSection(
                  rowColor: row,
                  header: Row(
                    children: [
                      Flexible(child: Text(listing.title)),
                      if (installed) ...[
                        const SizedBox(width: 6),
                        Icon(CupertinoIcons.checkmark_circle_fill, size: 17, color: SystemColors.green.resolveFrom(context)),
                      ],
                    ],
                  ),
                  footer: Column(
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
                    SettingsValueRow(title: L10n.text('Size'), value: _size(listing.size)),
                    if (listing.license.isNotEmpty) SettingsValueRow(title: L10n.text('License'), value: listing.license),
                    if (blocks.isNotEmpty)
                      FormRow(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(L10n.text('censor.model.finds'), style: TegnalType.style(13, color: secondary)),
                            const SizedBox(height: 4),
                            Text(blocks.join(', '), style: TegnalType.style(13, color: TegnalColors.label.resolveFrom(context))),
                          ],
                        ),
                      ),
                    if (working)
                      FormRow(
                        child: Row(
                          children: [
                            Expanded(
                              child: store.phase == CensorModelPhaseKind.installing
                                  ? Text(L10n.text('Preparing the model…'), style: TegnalType.style(15, color: secondary))
                                  : ClipRRect(
                                      borderRadius: BorderRadius.circular(2),
                                      child: LinearProgressBar(value: store.progress, color: TegnalColors.tint.resolveFrom(context)),
                                    ),
                            ),
                            CupertinoButton(padding: const EdgeInsets.only(left: 12), onPressed: store.cancel, child: Text(L10n.text('Cancel'))),
                          ],
                        ),
                      )
                    else if (!installed)
                      SettingsLinkRow(
                        key: const Key('censor.downloadModel'),
                        title: L10n.text('Download Model'),
                        icon: CupertinoIcons.arrow_down_circle,
                        tinted: true,
                        chevron: false,
                        onTap: store.isBusy ? null : () => store.download([listing]),
                      )
                    else ...[
                      if (store.updateAvailable(listing))
                        SettingsLinkRow(
                          title: L10n.text('Update Model'),
                          icon: CupertinoIcons.arrow_2_circlepath,
                          tinted: true,
                          chevron: false,
                          onTap: store.isBusy ? null : () => store.download([listing]),
                        ),
                      SettingsLinkRow(
                        key: const Key('censor.deleteModel'),
                        title: L10n.text('Delete Model'),
                        destructive: true,
                        chevron: false,
                        onTap: CensorState.shared?.locked == true ? null : () => _delete(listing),
                      ),
                    ],
                  ],
                );
              }(),
              settingsSectionGap,
            ],
            if (store.phase == CensorModelPhaseKind.loadingList) const Center(child: CupertinoActivityIndicator()),
          ],
        );
      },
    );
  }
}

/// A thin progress bar.
class LinearProgressBar extends StatelessWidget {
  const LinearProgressBar({super.key, required this.value, required this.color});
  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 4,
    child: Stack(
      children: [
        Positioned.fill(child: ColoredBox(color: TegnalColors.separator.resolveFrom(context))),
        FractionallySizedBox(
          widthFactor: value.clamp(0, 1),
          child: ColoredBox(color: color),
        ),
      ],
    ),
  );
}

/// TEGNAL's own all-ages illustration, covered as a recipe would cover an image (`CensorPreview`): the recipe in use, or the
/// one of [recipeID]. The models run on it once; changes to blocks, effects, order and modes only redraw. Touch and hold to
/// see it uncovered.
class CensorPreview extends StatefulWidget {
  const CensorPreview({super.key, required this.height, this.recipeID, this.inset = true});
  final double height;

  /// A preset's id or Advanced's; null for the recipe in use.
  final String? recipeID;

  /// In a list row the picture keeps 8 pt from the row's edges.
  final bool inset;

  @override
  State<CensorPreview> createState() => _CensorPreviewState();
}

class _CensorPreviewState extends State<CensorPreview> {
  static const _asset = 'assets/study/mascot/StudyMascot-full-body.webp';
  static Uint8List? _bytes;
  static ui.Image? _source;
  static List<CensorDetection>? _finds;
  static String? _findsFor;

  ui.Image? _covered;
  bool _showsOriginal = false;
  String? _drawnFor;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _censorListenable().addListener(_refresh);
    _refresh();
  }

  @override
  void didUpdateWidget(CensorPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recipeID != widget.recipeID) _refresh();
  }

  @override
  void dispose() {
    _censorListenable().removeListener(_refresh);
    _covered?.dispose();
    super.dispose();
  }

  String get _installedKey =>
      [for (final listing in CensorModelStore.shared?.installed ?? const <CensorModelListing>[]) '${listing.id}-${listing.version}'].join(',');

  CensorRecipe get _recipe {
    final settings = CensorState.shared!.settings;
    return widget.recipeID == null ? settings.recipe : settings.recipeFor(widget.recipeID!);
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    final installed = _installedKey;
    if (_bytes == null) {
      final data = await rootBundle.load(_asset);
      _bytes = data.buffer.asUint8List();
      final codec = await ui.instantiateImageCodec(_bytes!);
      _source = (await codec.getNextFrame()).image;
      codec.dispose();
    }
    if (installed.isEmpty) {
      if (mounted) setState(() => _covered = null);
      return;
    }
    if (_findsFor != installed) {
      _finds = null;
      if (mounted) setState(() {});
      try {
        _finds = await CensorEngine.shared.previewFinds(_bytes!);
        _findsFor = installed;
      } on Object {
        return;
      }
    }
    final recipe = _recipe;
    final key = '${recipe.signature}#$installed';
    if (key == _drawnFor || generation != _generation) return;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    if (generation != _generation || !mounted) return;
    final drawn = await CensorRenderer.compose(_source!, CensorEngine.assign(_finds!, recipe.layers));
    if (!mounted || generation != _generation) {
      drawn?.dispose();
      return;
    }
    setState(() {
      _covered?.dispose();
      _covered = drawn;
      _drawnFor = key;
    });
  }

  @override
  Widget build(BuildContext context) {
    final noModel = (CensorModelStore.shared?.installed ?? const []).isEmpty;
    final source = _source;
    final shown = _showsOriginal ? source : (_covered ?? source);
    return GestureDetector(
      key: const Key('censor.preview'),
      onLongPressStart: (_) => setState(() => _showsOriginal = true),
      onLongPressEnd: (_) => setState(() => _showsOriginal = false),
      child: Semantics(
        label: L10n.text('Preview'),
        image: true,
        child: Padding(
          padding: EdgeInsets.all(widget.inset ? 8 : 0),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Container(
              height: widget.height,
              width: double.infinity,
              color: const Color(0xD9000000),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (shown != null)
                    Positioned.fill(
                      child: Opacity(
                        opacity: _covered == null && !_showsOriginal && !noModel ? 0.35 : 1,
                        child: RawImage(image: shown, fit: BoxFit.contain, filterQuality: FilterQuality.medium),
                      ),
                    ),
                  if (noModel)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: ShapeDecoration(color: FormColors.row.resolveFrom(context).withValues(alpha: 0.9), shape: const StadiumBorder()),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(CupertinoIcons.arrow_down_circle, size: 16, color: TegnalColors.label.resolveFrom(context)),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              L10n.text('Download a model to see the preview.'),
                              style: TegnalType.style(13, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (_finds == null)
                    const CupertinoActivityIndicator(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
