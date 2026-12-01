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
import '../../core/support/l10n.dart';
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../library/folder_order_view.dart';
import '../settings/settings_page.dart';
import '../settings/settings_rows.dart';
import '../design/app_sheet.dart';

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
          const ColoredBox(color: Color(0xFF111111), child: Center(child: Icon(CupertinoIcons.eye_slash, size: 40, color: Color(0x99FFFFFF)))),
        ],
      );
    }
    return ClipRect(child: ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 48, sigmaY: 48, tileMode: TileMode.clamp), child: child));
  }
}

/// How Settings names and draws each published model's layer (`CensorLayerStyle`).
abstract final class CensorLayerStyle {
  static String title(String modelID, CensorModelListing? listing) => switch (modelID) {
    'deepghs-eye-v1-n' => L10n.text('censor.layer.eyes'),
    'booru-yolo-aa22' => L10n.text('censor.layer.body'),
    'deepghs-censor-v1-n' || 'deepghs-censor-v1-s' => L10n.text('censor.layer.exposed'),
    'foot-anime-v3' => L10n.text('censor.layer.feet'),
    _ => listing?.title ?? modelID,
  };

  static IconData symbol(String modelID) => switch (modelID) {
    'deepghs-eye-v1-n' => CupertinoIcons.eye_fill,
    'booru-yolo-aa22' => CupertinoIcons.person_fill,
    'foot-anime-v3' => CupertinoIcons.hand_raised_fill,
    _ => CupertinoIcons.exclamationmark_shield_fill,
  };

  static CupertinoDynamicColor tint(String modelID) => switch (modelID) {
    'deepghs-eye-v1-n' => SystemColors.indigo,
    'booru-yolo-aa22' => SystemColors.orange,
    'foot-anime-v3' => SystemColors.teal,
    _ => SystemColors.red,
  };

  /// One line saying what the layer does, for its row.
  static String summary(CensorLayer layer, List<String> classes) {
    if (!layer.enabled) return L10n.text('settings.value.off');
    final parts = layer.effect == CensorEffect.band ? [layer.effect.title] : [layer.effect.title, layer.effectiveShape.title];
    if (layer.mode == CensorMode.keep) parts.add(CensorMode.keep.title);
    if (layer.overlayText.isNotEmpty) parts.add('“${layer.overlayText}”');
    final all = CensorPart.partsFor(classes.toSet());
    final on = all.where((part) => !layer.disabledParts.contains(part.id)).length;
    if (on < all.length) parts.add(L10n.text('%@ of %@ parts', ['$on', '${all.length}']));
    return parts.join(' · ');
  }
}

/// The section under Safe Mode in Image Mode's Start & Safe Mode page.
class CensorSettingsLink extends StatelessWidget {
  const CensorSettingsLink({super.key, this.rowColor});
  final Color? rowColor;

  @override
  Widget build(BuildContext context) {
    final state = CensorState.shared;
    if (state == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => FormSection(
        rowColor: rowColor ?? FormColors.listRow.resolveFrom(context),
        footer: Text(L10n.text('Covers explicit parts of images on this device. While it is on, Comics Mode and Video Mode are closed, as in Safe Mode.')),
        children: [
          SettingsLinkRow(
            title: L10n.text('Censor'),
            icon: CupertinoIcons.square_grid_2x2_fill,
            tile: SystemColors.blue,
            value: L10n.text(state.enabled ? 'settings.value.on' : 'settings.value.off'),
            onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => const CensorSettingsView())),
          ),
        ],
      ),
    );
  }
}

Listenable _censorListenable() => Listenable.merge([?CensorState.shared, ?CensorModelStore.shared]);

List<CensorLayer> _layers() {
  final state = CensorState.shared!, store = CensorModelStore.shared!;
  return state.settings.layersFor([for (final listing in store.models) listing.id]);
}

CensorModelListing? _listing(String id) => CensorModelStore.shared?.models.where((listing) => listing.id == id).firstOrNull;

void _update(CensorLayer layer) {
  final state = CensorState.shared!;
  state.settings = state.settings.update(layer);
}

String _size(int bytes) => bytes >= 1 << 20 ? '${(bytes / (1 << 20)).toStringAsFixed(1)} MB' : '${(bytes / 1024).round()} KB';

String _modelName(String id) => CensorLayerStyle.title(id, _listing(id));

/// Image Mode's censor (`CensorSettingsView`): on or off, a live preview, the models, and the layers.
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

  Future<void> _confirmReset() async {
    final reset = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Restore Default Layers?')),
        message: Text(L10n.text('Every layer\'s order, effect, mode and parts go back to how they started. Downloaded models stay.')),
        actions: [CupertinoActionSheetAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Restore')))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (reset != true) return;
    final state = CensorState.shared!;
    state.settings = state.settings.copyWith(layers: CensorSettings.defaultLayers);
  }

  void _reorder() {
    final layers = _layers();
    showAppSheet<void>(
      context,
      builder: (context, controller) => FolderOrderView<String>(
        title: 'censor.reorder',
        footer: L10n.text('censor.reorder.footer'),
        folders: [for (final layer in layers) (id: layer.modelID, name: _modelName(layer.modelID))],
        save: (order) {
          final state = CensorState.shared!;
          state.settings = state.settings.copyWith(layers: [for (final id in order) layers.firstWhere((layer) => layer.modelID == id)]);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = CensorState.shared, store = CensorModelStore.shared;
    if (state == null || store == null) return const SizedBox.shrink();
    final row = (widget.sheet ? FormColors.row : FormColors.listRow).resolveFrom(context);
    return ListenableBuilder(
      listenable: _censorListenable(),
      builder: (context, _) {
        final layers = _layers();
        final missing = store.missing;
        return SettingsPage(
          title: L10n.text('Censor'),
          sheet: widget.sheet,
          trailing: widget.sheet
              ? CupertinoButton(padding: EdgeInsets.zero, onPressed: () => Navigator.of(context).pop(), child: Text(L10n.text('Done')))
              : null,
          children: [
            FormSection(
              rowColor: row,
              footer: Text(
                L10n.text(
                  store.installed.isEmpty
                      ? 'Download a detection model below to turn this on.'
                      : 'The viewer checks each image on this device and covers the parts chosen below. Until an image is checked, and if it cannot be, it stays strongly blurred. Thumbnails, animations and videos are blurred whole.',
                ),
              ),
              children: [
                SettingsToggleRow(
                  title: L10n.text('Censor Images'),
                  icon: CupertinoIcons.square_grid_2x2_fill,
                  value: state.enabled,
                  onChanged: store.installed.isEmpty && !state.enabled ? null : (value) => state.settings = state.settings.copyWith(enabled: value),
                ),
              ],
            ),
            settingsSectionGap,
            FormSection(
              rowColor: row,
              footer: Text(L10n.text("Shown on TEGNAL's own illustration. Touch and hold to see it uncovered.")),
              children: const [CensorPreview(height: 280)],
            ),
            if (missing.isNotEmpty) ...[
              settingsSectionGap,
              FormSection(
                rowColor: row,
                footer: Text(L10n.text("Each layer needs its own model. Download them all at once, or one at a time on each layer's page.")),
                children: [
                  SettingsLinkRow(
                    title: L10n.text('Download All Models (%@)', [_size(missing.fold(0, (sum, listing) => sum + listing.size))]),
                    icon: CupertinoIcons.arrow_down_circle_fill,
                    tinted: true,
                    chevron: false,
                    onTap: store.isBusy ? null : () => store.download(missing),
                  ),
                  if (store.progressText(_modelName) case final progress?) SettingsValueRow(title: progress, value: '', small: true),
                ],
              ),
            ],
            settingsSectionGap,
            FormSection(
              rowColor: row,
              header: Row(
                children: [
                  Expanded(child: Text(L10n.text('Layers'))),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(0, 28),
                    onPressed: layers.length > 1 ? _reorder : null,
                    child: Text(L10n.text('censor.reorder'), style: TegnalType.style(15, color: TegnalColors.tint.resolveFrom(context))),
                  ),
                ],
              ),
              footer: Text(L10n.text('censor.layers.footer.v2')),
              children: [for (final layer in layers) _LayerRow(layer: layer)],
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
            ] else if (store.phase == CensorModelPhaseKind.loadingList) ...[
              settingsSectionGap,
              const Center(child: CupertinoActivityIndicator()),
            ],
            settingsSectionGap,
            FormSection(
              rowColor: row,
              children: [SettingsLinkRow(title: L10n.text('Restore Default Layers'), destructive: true, chevron: false, onTap: _confirmReset)],
            ),
          ],
        );
      },
    );
  }
}

class _LayerRow extends StatelessWidget {
  const _LayerRow({required this.layer});
  final CensorLayer layer;

  @override
  Widget build(BuildContext context) {
    final store = CensorModelStore.shared!;
    final listing = _listing(layer.modelID);
    final installed = listing != null && store.installedCopy(listing) != null;
    return FormRow(
      minHeight: 64,
      separatorInset: 61,
      onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => CensorLayerView(modelID: layer.modelID))),
      child: Row(
        children: [
          SettingsIconTile(icon: CensorLayerStyle.symbol(layer.modelID), tint: CensorLayerStyle.tint(layer.modelID).resolveFrom(context), size: 30),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_modelName(layer.modelID), style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
                const SizedBox(height: 2),
                Text(
                  installed ? CensorLayerStyle.summary(layer, listing.classes) : L10n.text('Model not downloaded'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(13, color: installed ? TegnalColors.secondaryLabel.resolveFrom(context) : SystemColors.orange.resolveFrom(context)),
                ),
              ],
            ),
          ),
          if (installed) ...[
            const SizedBox(width: 8),
            CupertinoSwitch(value: layer.enabled, onChanged: (value) => _update(layer.copyWith(enabled: value))),
          ],
          const SizedBox(width: 6),
          Icon(CupertinoIcons.chevron_forward, size: 15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
        ],
      ),
    );
  }
}

/// One model's layer (`CensorLayerView`): what it does with its finds, how it covers, and which parts count.
class CensorLayerView extends StatefulWidget {
  const CensorLayerView({super.key, required this.modelID});
  final String modelID;

  @override
  State<CensorLayerView> createState() => _CensorLayerViewState();
}

class _CensorLayerViewState extends State<CensorLayerView> {
  bool _finer = false;
  late final TextEditingController _words = TextEditingController(text: CensorState.shared!.settings.layer(widget.modelID).text);

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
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
    final row = FormColors.listRow.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return ListenableBuilder(
      listenable: _censorListenable(),
      builder: (context, _) {
        final store = CensorModelStore.shared!;
        final layer = CensorState.shared!.settings.layer(widget.modelID);
        final listing = _listing(widget.modelID);
        final installed = listing != null && store.installedCopy(listing) != null;
        final parts = CensorPart.partsFor((listing?.classes ?? const []).toSet());
        final keep = layer.mode == CensorMode.keep;
        final categories = {for (final part in parts) part.category};
        final shapes = [
          for (final shape in CensorShape.values)
            if ((shape != CensorShape.outline || listing?.masks == true) && (shape != CensorShape.whole || !keep)) shape,
        ];
        Widget share(String title, double value, ({double min, double max}) range, ValueChanged<double> changed) => FormRow(
          minHeight: 76,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(title, style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)))),
                  Text('${(value * 100).toStringAsFixed(1)}%', style: TegnalType.style(17, color: secondary)),
                ],
              ),
              SizedBox(
                width: double.infinity,
                child: CupertinoSlider(
                  value: value.clamp(range.min, range.max),
                  min: range.min,
                  max: range.max,
                  divisions: ((range.max - range.min) / 0.005).round(),
                  onChanged: changed,
                ),
              ),
            ],
          ),
        );
        return SettingsPage(
          title: _modelName(widget.modelID),
          children: [
            FormSection(rowColor: row, children: const [CensorPreview(height: 220)]),
            settingsSectionGap,
            FormSection(
              rowColor: row,
              children: [SettingsToggleRow(title: L10n.text('Use This Layer'), value: layer.enabled, onChanged: (value) => _update(layer.copyWith(enabled: value)))],
            ),
            settingsSectionGap,
            FormSection(
              rowColor: row,
              footer: Text(
                L10n.text(
                  keep
                      ? 'Keep: only the parts chosen below stay as they are, and the effect covers everything else. When none is found, it covers the whole image.'
                      : 'Cover: the effect covers the parts chosen below.',
                ),
              ),
              children: [
                SettingsSegmentedRow<CensorMode>(
                  options: [for (final mode in CensorMode.values) (mode, mode.title)],
                  selected: layer.mode,
                  onSelected: (mode) => _update(
                    layer.copyWith(mode: mode, shape: mode == CensorMode.keep && layer.shape == CensorShape.whole ? CensorShape.box : null),
                  ),
                ),
              ],
            ),
            settingsSectionGap,
            FormSection(
              rowColor: row,
              header: Text(L10n.text('Effect')),
              footer: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (layer.effect == CensorEffect.band)
                    Text(L10n.text('Band: finds side by side, such as a pair of eyes, are covered by one long black bar along them.')),
                  Text(L10n.text('Repeated Words: shown again and again over the covered area. Leave empty for none.')),
                  Text(
                    L10n.text(
                      keep
                          ? "Strength is the mosaic block or blur size. Visible Margin widens what stays visible around each kept part. Both are shares of the image's longer side."
                          : "Strength is the mosaic block or blur size. Margin widens the cover past each part. Both are shares of the image's longer side.",
                    ),
                  ),
                ],
              ),
              children: [
                SettingsSegmentedRow<CensorEffect>(
                  options: [for (final effect in CensorEffect.values) (effect, effect.title)],
                  selected: layer.effect,
                  onSelected: (effect) => _update(layer.copyWith(effect: effect)),
                ),
                if (layer.effect != CensorEffect.band)
                  SettingsSegmentedRow<CensorShape>(
                    options: [for (final shape in shapes) (shape, shape.title)],
                    selected: shapes.contains(layer.shape) ? layer.shape : CensorShape.box,
                    onSelected: (shape) => _update(layer.copyWith(shape: shape)),
                  ),
                FormRow(
                  child: Row(
                    children: [
                      Text(L10n.text('Repeated Words'), style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context))),
                      const SizedBox(width: 12),
                      Expanded(
                        child: CupertinoTextField.borderless(
                          controller: _words,
                          placeholder: L10n.text('censor.text.placeholder'),
                          textAlign: TextAlign.right,
                          maxLength: CensorSettings.maximumText,
                          maxLengthEnforcement: MaxLengthEnforcement.enforced,
                          textInputAction: TextInputAction.done,
                          style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                          onChanged: (text) => _update(CensorState.shared!.settings.layer(widget.modelID).copyWith(text: text)),
                        ),
                      ),
                    ],
                  ),
                ),
                FormRow(
                  onTap: () => setState(() => _finer = !_finer),
                  child: Row(
                    children: [
                      Expanded(child: Text(L10n.text('Fine Tuning'), style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)))),
                      AnimatedRotation(
                        turns: _finer ? 0.25 : 0,
                        duration: const Duration(milliseconds: 200),
                        child: Icon(CupertinoIcons.chevron_forward, size: 15, color: TegnalColors.tint.resolveFrom(context)),
                      ),
                    ],
                  ),
                ),
                if (_finer) ...[
                  if (layer.effect.hasStrength)
                    share(L10n.text('Strength'), layer.strength, CensorSettings.strengthRange, (value) => _update(layer.copyWith(strength: value))),
                  share(L10n.text(keep ? 'Visible Margin' : 'Margin'), layer.margin, CensorSettings.marginRange, (value) => _update(layer.copyWith(margin: value))),
                  if (layer.overlayText.isNotEmpty && layer.effect != CensorEffect.band)
                    share(L10n.text('Word Size'), layer.textSize, CensorSettings.textSizeRange, (value) => _update(layer.copyWith(textSize: value))),
                ],
              ],
            ),
            for (final category in CensorPartCategory.values)
              if (parts.where((part) => part.category == category).toList() case final group when group.isNotEmpty) ...[
                settingsSectionGap,
                FormSection(
                  rowColor: row,
                  header: Row(
                    children: [
                      Expanded(
                        child: Text(L10n.text(keep ? 'Parts to Keep' : 'Parts to Cover') + (categories.length == 1 ? '' : ' · ${category.title}')),
                      ),
                      () {
                        final allOn = group.every((part) => !layer.disabledParts.contains(part.id));
                        return CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(0, 28),
                          onPressed: () => _update(
                            layer.copyWith(
                              disabledParts: allOn
                                  ? {...layer.disabledParts, for (final part in group) part.id}
                                  : layer.disabledParts.difference({for (final part in group) part.id}),
                            ),
                          ),
                          child: Text(L10n.text(allOn ? 'Turn All Off' : 'Turn All On'), style: TegnalType.style(15, color: TegnalColors.tint.resolveFrom(context))),
                        );
                      }(),
                    ],
                  ),
                  footer: category == CensorPartCategory.act
                      ? Text(L10n.text("The model's author never described these; the names are TEGNAL's reading of what they find."))
                      : null,
                  children: [
                    for (final part in group)
                      SettingsToggleRow(
                        title: part.title,
                        value: !layer.disabledParts.contains(part.id),
                        onChanged: (on) => _update(
                          layer.copyWith(disabledParts: on ? layer.disabledParts.difference({part.id}) : {...layer.disabledParts, part.id}),
                        ),
                      ),
                  ],
                ),
              ],
            if (listing != null) ...[
              settingsSectionGap,
              FormSection(
                rowColor: row,
                header: Text(L10n.text('Detection Model')),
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
                  SettingsValueRow(title: L10n.text('Model'), value: listing.title),
                  SettingsValueRow(title: L10n.text('Size'), value: _size(listing.size)),
                  if (listing.license.isNotEmpty) SettingsValueRow(title: L10n.text('License'), value: listing.license),
                  if (store.phaseModel == listing.id &&
                      (store.phase == CensorModelPhaseKind.downloading || store.phase == CensorModelPhaseKind.installing))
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
                    SettingsLinkRow(title: L10n.text('Delete Model'), destructive: true, chevron: false, onTap: () => _delete(listing)),
                  ],
                ],
              ),
            ],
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
        FractionallySizedBox(widthFactor: value.clamp(0, 1), child: ColoredBox(color: color)),
      ],
    ),
  );
}

/// TEGNAL's own all-ages illustration, covered as the current layers would cover an image (`CensorPreview`). The models run
/// on it once; changes to effects, order, modes and parts only redraw. Touch and hold to see it uncovered.
class CensorPreview extends StatefulWidget {
  const CensorPreview({super.key, required this.height});
  final double height;

  @override
  State<CensorPreview> createState() => _CensorPreviewState();
}

class _CensorPreviewState extends State<CensorPreview> {
  static const _asset = 'assets/study/mascot/StudyMascot-full-body.webp';
  static Uint8List? _bytes;
  static ui.Image? _source;
  static Map<String, List<CensorDetection>>? _finds;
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
  void dispose() {
    _censorListenable().removeListener(_refresh);
    _covered?.dispose();
    super.dispose();
  }

  String get _installedKey => [for (final listing in CensorModelStore.shared?.installed ?? const <CensorModelListing>[]) '${listing.id}-${listing.version}'].join(',');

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
    final settings = CensorState.shared!.settings;
    final key = '${settings.signature}#$installed';
    if (key == _drawnFor || generation != _generation) return;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    if (generation != _generation || !mounted) return;
    final finds = _finds!;
    final layers = <(CensorLayer, List<CensorDetection>)>[
      for (final layer in settings.layersFor([for (final listing in CensorModelStore.shared!.installed) listing.id]))
        if (finds[layer.modelID] case final found?)
          (layer, [for (final find in found) if (!layer.excludedClassNames.contains(find.className)) find]),
    ];
    final drawn = await CensorRenderer.compose(_source!, layers);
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
      onLongPressStart: (_) => setState(() => _showsOriginal = true),
      onLongPressEnd: (_) => setState(() => _showsOriginal = false),
      child: Semantics(
        label: L10n.text('Preview'),
        image: true,
        child: Padding(
          padding: const EdgeInsets.all(8),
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
                          Text(L10n.text('Download a model to see the preview.'), style: TegnalType.style(13, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context))),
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
