import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;

import '../design/grouped_form.dart';
import '../design/ios_controls.dart';
import '../design/pull_down_menu.dart';
import '../design/tegnal_theme.dart';
import 'settings_split.dart';

/// A row title, with the setting's info button beside it when it has help.
class SettingsTitle extends StatelessWidget {
  const SettingsTitle(this.title, {super.key, this.help, this.style});
  final String title;
  final String? help;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(child: Text(title, style: style)),
      if (help != null) ...[const SizedBox(width: 4), FormHelpButton(title: title, message: help!)],
    ],
  );
}

/// A settings list row whose title has an info button, as measured on iOS 26.
const double settingsHelpRowHeight = 61;

/// The leading width of a `Label` row: the symbol centers 28 pt in, the title starts at 56 pt.
const double settingsIconInset = 56;

/// The coloured tile before a settings row's title, as `SettingsIconTile` draws it on iOS (and the system Settings
/// app): 29 pt, growing with the text size, a continuous rounded square of radius 0.24 × its side filled with the system
/// tint, and a white semibold symbol at 52 % of its side.
class SettingsIconTile extends StatelessWidget {
  const SettingsIconTile({super.key, this.icon, this.glyph, required this.tint, this.size = 29}) : assert(icon != null || glyph != null);

  /// The Cupertino icon nearest the iOS SF Symbol.
  final IconData? icon;

  /// A drawn white symbol of the given size, for SF Symbols without a Cupertino icon.
  final Widget Function(double size)? glyph;

  /// A system colour ([SystemColors]), resolved for the current appearance.
  final Color tint;
  final double size;

  @override
  Widget build(BuildContext context) {
    final side = MediaQuery.textScalerOf(context).scale(size);
    return ExcludeSemantics(
      child: Container(
        width: side,
        height: side,
        alignment: Alignment.center,
        decoration: ShapeDecoration(
          color: tint,
          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(side * 0.24)),
        ),
        child: glyph?.call(side * 0.52) ?? Icon(icon, size: side * 0.52, color: const Color(0xFFFFFFFF), fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// A [SettingsIconTile] in a row's 24 pt leading slot, centred 28 pt in so the title still starts at
/// [settingsIconInset], as iOS lays out a `Label` with a tile.
class SettingsLeadingTile extends StatelessWidget {
  const SettingsLeadingTile({super.key, this.icon, this.glyph, required this.tint});
  final IconData? icon;
  final Widget Function(double size)? glyph;
  final Color tint;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 24,
    child: OverflowBox(
      maxWidth: double.infinity,
      maxHeight: double.infinity,
      fit: OverflowBoxFit.deferToChild,
      child: SettingsIconTile(icon: icon, glyph: glyph, tint: tint),
    ),
  );
}

/// `Label` in a settings list: a tinted symbol before the title, with a chevron for links.
/// Buttons tint their titles; navigation links keep them in the label color.
class SettingsLinkRow extends StatelessWidget implements FormSeparatorInset {
  const SettingsLinkRow({
    super.key,
    required this.title,
    this.icon,
    this.symbol,
    this.onTap,
    this.tinted = false,
    this.chevron = true,
    this.value,
    this.destructive = false,
    this.help,
    this.color,
    this.tile,
    this.trailing,
  });

  /// The tint of the icon and tinted title when a screen sets its own.
  final Color? color;

  /// Draws [icon] as a [SettingsIconTile] in this system colour, as the iOS settings lists do.
  final CupertinoDynamicColor? tile;

  /// Shown before the value and chevron (a badge such as 베타).
  final Widget? trailing;
  final String title;

  /// A help button after the title, as `SettingsInfoButton` beside a button.
  final String? help;
  final IconData? icon;
  final Widget Function(Color color)? symbol;
  final VoidCallback? onTap;
  final bool tinted;
  final bool chevron;
  final String? value;
  final bool destructive;

  /// Rows that lead with an icon start their line under the title.
  @override
  double get separatorInset => icon != null || symbol != null ? settingsIconInset : 16;

  @override
  Widget build(BuildContext context) {
    // In a split Settings' list a row that opens a page shows it beside the list, and is marked while it does.
    final split = SettingsSplit.listOf(context);
    final id = 'row.$title';
    final selected = split?.isShowing(id) ?? false;
    final tap = onTap;
    final white = const Color(0xFFFFFFFF);
    final tint = destructive ? CupertinoColors.systemRed.resolveFrom(context) : color ?? TegnalColors.tint.resolveFrom(context);
    final enabled = onTap != null;
    final hasIcon = icon != null || symbol != null;
    final label = selected ? white : (tinted || destructive ? tint : TegnalColors.label.resolveFrom(context));
    final row = FormRow(
      onTap: split == null || tap == null ? tap : () => split.tapping(id, tap),
      minHeight: help == null ? 52 : settingsHelpRowHeight,
      separatorInset: separatorInset,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: Row(
          children: [
            if (tile != null && hasIcon) ...[
              SettingsLeadingTile(
                icon: icon,
                glyph: symbol == null
                    ? null
                    : (size) => SizedBox.square(
                        dimension: size,
                        child: FittedBox(child: symbol!(const Color(0xFFFFFFFF))),
                      ),
                tint: tile!.resolveFrom(context),
              ),
              const SizedBox(width: 16),
            ] else if (hasIcon) ...[
              SizedBox(
                width: 24,
                child: Center(child: symbol?.call(tint) ?? Icon(icon, size: 22, color: tint)),
              ),
              const SizedBox(width: 16),
            ],
            Expanded(
              child: help == null
                  ? Text(title, style: TegnalType.style(17, color: label))
                  : SettingsTitle(
                      title,
                      help: help,
                      style: TegnalType.style(17, color: label),
                    ),
            ),
            if (trailing != null) ...[trailing!, const SizedBox(width: 6)],
            if (value != null) ...[
              if (split == null)
                Text(value!, style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context)))
              else
                // The list column is narrow: a long address gives way to the title.
                Flexible(
                  child: Text(
                    value!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TegnalType.style(17, color: selected ? white.withValues(alpha: 0.8) : TegnalColors.secondaryLabel.resolveFrom(context)),
                  ),
                ),
              const SizedBox(width: 6),
            ],
            // A split list's rows are buttons that show their page beside it, without the chevron of a push.
            if (chevron && split == null) Icon(CupertinoIcons.chevron_right, size: 15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
          ],
        ),
      ),
    );
    return Semantics(
      button: enabled,
      selected: split == null ? null : selected,
      child: selected ? SettingsSplitSelection(child: row) : row,
    );
  }
}

/// `Toggle` with an optional help button, its switch at the trailing edge.
class SettingsToggleRow extends StatelessWidget implements FormSeparatorInset {
  const SettingsToggleRow({super.key, required this.title, required this.value, required this.onChanged, this.help, this.icon, this.tint});

  /// The on track's color when a screen sets its own tint.
  final Color? tint;
  final String title;
  final String? help;
  final bool value;
  final ValueChanged<bool>? onChanged;

  /// A tinted symbol before the title, as `Label` in a toggle shows it.
  final IconData? icon;

  @override
  double get separatorInset => icon != null ? settingsIconInset : 16;

  @override
  Widget build(BuildContext context) => FormRow(
    minHeight: help == null ? 52 : settingsHelpRowHeight,
    separatorInset: separatorInset,
    child: Row(
      children: [
        if (icon != null) ...[
          SizedBox(
            width: 24,
            child: Center(child: Icon(icon, size: 22, color: TegnalColors.tint.resolveFrom(context))),
          ),
          const SizedBox(width: 16),
        ],
        Expanded(child: SettingsTitle(title, help: help)),
        const SizedBox(width: 8),
        // Native switches sit 2 pt closer to the row's trailing edge than text does.
        Transform.translate(
          offset: const Offset(2, 0),
          child: TegnalSwitch(value: value, onChanged: onChanged, tint: tint),
        ),
      ],
    ),
  );
}

/// `Picker` in its menu style: the choice and a chevron pair open a pull-down menu.
/// A picker inside its own row (`.pickerStyle(.menu)` beside a label) shows the choice tinted.
class SettingsPickerRow<T> extends StatelessWidget {
  const SettingsPickerRow({
    super.key,
    required this.title,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.help,
    this.tinted = false,
    this.enabled = true,
    this.color,
  });

  /// The choice's and chevrons' color when a screen sets its own; otherwise grey, or the tint when [tinted].
  final Color? color;
  final String title;
  final String? help;
  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final bool tinted;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final color = this.color ?? (tinted ? TegnalColors.tint.resolveFrom(context) : TegnalColors.secondaryLabel.resolveFrom(context));
    final current = options.where((option) => option.$1 == selected).firstOrNull?.$2 ?? '';
    return Builder(
      builder: (context) => FormRow(
        minHeight: help == null ? 52 : settingsHelpRowHeight,
        onTap: enabled
            ? () async {
                final value = await showPullDownMenu<T>(
                  context,
                  anchor: anchorRectOf(context),
                  items: [for (final (value, label) in options) PullDownMenuItem(value: value, title: label, checked: value == selected)],
                );
                if (value != null) onSelected(value);
              }
            : null,
        child: Opacity(
          opacity: enabled ? 1 : 0.4,
          child: Row(
            children: [
              Expanded(child: SettingsTitle(title, help: help)),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.45),
                child: Text(
                  current,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TegnalType.style(17, color: color),
                ),
              ),
              const SizedBox(width: 4),
              Icon(CupertinoIcons.chevron_up_chevron_down, size: 15, color: color),
            ],
          ),
        ),
      ),
    );
  }
}

/// `LabeledContent`: a title and its value in the secondary color.
class SettingsValueRow extends StatelessWidget {
  const SettingsValueRow({super.key, required this.title, required this.value, this.small = false, this.help});
  final String title;
  final String value;
  final bool small;

  /// A help button after the title (`SettingsHelpLabel`).
  final String? help;

  @override
  Widget build(BuildContext context) {
    final size = small ? 13.0 : 17.0;
    final style = TegnalType.style(size, color: TegnalColors.label.resolveFrom(context));
    return FormRow(
      minHeight: help == null ? 52 : settingsHelpRowHeight,
      child: Row(
        children: [
          Expanded(
            child: help == null ? Text(title, style: style) : SettingsTitle(title, help: help, style: style),
          ),
          Text(value, style: TegnalType.style(size, color: TegnalColors.secondaryLabel.resolveFrom(context))),
        ],
      ),
    );
  }
}

/// A segmented picker under its title, as the column pickers lay out.
class SettingsSegmentedRow<T> extends StatelessWidget {
  const SettingsSegmentedRow({super.key, this.title, this.help, this.note, required this.options, required this.selected, required this.onSelected});
  final String? title;
  final String? help;

  /// A quiet line under the picker.
  final String? note;
  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) => Padding(
    // Measured on iOS 26 lists: 14 pt around a lone picker, 19.5 / 17.5 pt around a titled one.
    padding: EdgeInsets.fromLTRB(16, title == null ? 14 : 19.5, 16, title == null ? 14 : 17.5),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null) ...[
          SettingsTitle(
            title!,
            help: help,
            style: TegnalType.style(15, color: TegnalColors.label.resolveFrom(context)),
          ),
          const SizedBox(height: 8),
        ],
        TegnalSegmented<T>(options: options, selected: selected, onSelected: onSelected),
        if (note != null) ...[const SizedBox(height: 8), Text(note!, style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context)))],
      ],
    ),
  );
}

/// A split Settings' list row while its page shows: filled with the accent colour, as the system Settings marks it.
class SettingsSplitSelection extends StatelessWidget {
  const SettingsSplitSelection({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(color: TegnalColors.tint.resolveFrom(context), child: child);
}
