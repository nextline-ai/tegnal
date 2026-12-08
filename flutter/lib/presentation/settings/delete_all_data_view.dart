import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/backup/automatic_backups.dart';
import '../../core/backup/backup_container.dart';
import '../../core/support/l10n.dart';
import '../../core/sync/library_drive_sync.dart';
import '../design/layout_metrics.dart';
import '../design/alert_dialog.dart';
import '../design/app_sheet.dart';
import '../design/glass.dart';
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import 'settings_rows.dart';

/// `DeleteAllDataSection`: the last section of Library Management in both modes. Start fresh, or remove everything
/// in Google Drive.
class DeleteAllDataSection extends StatelessWidget {
  const DeleteAllDataSection({super.key, required this.backups, this.sync});
  final AutomaticBackups backups;

  /// Library sync on Google Drive; null where this build has none.
  final LibraryDriveSync? sync;

  @override
  Widget build(BuildContext context) => FormSection(
    prominentHeader: true,
    rowColor: FormColors.listRow.resolveFrom(context),
    footer: Text(
      L10n.text(
        sync != null
            ? 'Start over with an empty library, or delete everything TEGNAL keeps in Google Drive.'
            : 'Start over with an empty library. Your data as it is now is backed up first.',
      ),
    ),
    children: [
      Semantics(
        identifier: 'settings.deleteAllData',
        child: SettingsLinkRow(
          title: L10n.text('Delete All Data'),
          icon: CupertinoIcons.trash,
          destructive: true,
          chevron: false,
          onTap: () => showAppSheet<void>(
            context,
            builder: (context, controller) => DeleteAllDataView(backups: backups, sync: sync, controller: controller),
          ),
        ),
      ),
    ],
  );
}

enum DeleteAllDataChoice {
  /// Back up, keep that backup longer, empty the libraries and settings here, and restart sync from them.
  startFresh,

  /// Remove the synced library, taste history and every backup from Google Drive.
  eraseDrive,
}

/// `DeleteAllDataView`: two ways to delete, each behind deliberate steps: choose, read and acknowledge what happens,
/// then hold a button. Keeping everything is the main button throughout.
class DeleteAllDataView extends StatefulWidget {
  const DeleteAllDataView({super.key, required this.backups, this.sync, this.controller});
  final AutomaticBackups backups;
  final LibraryDriveSync? sync;
  final ScrollController? controller;

  static const holdSeconds = 5;

  @override
  State<DeleteAllDataView> createState() => _DeleteAllDataViewState();
}

class _Effect {
  const _Effect(this.icon, this.tint, this.title, this.detail, {this.more});
  final IconData icon;
  final CupertinoDynamicColor tint;
  final String title;
  final String detail;

  /// A second sentence, looked up on its own and shown after [detail].
  final String? more;
}

class _DeleteAllDataViewState extends State<DeleteAllDataView> {
  bool _confirming = false;
  DeleteAllDataChoice? _choice;
  final _acknowledged = <String>{};
  bool _working = false;
  bool _erased = false;

  LibraryDriveSync? get _sync => widget.sync;
  bool get _syncOn => _sync?.enabled ?? false;

  /// Why Google Drive cannot be erased now; null when it can.
  String? get _driveUnavailable {
    final sync = _sync;
    if (sync == null || !sync.isConfigured) return L10n.text('Google Drive is not available in this version of TEGNAL.');
    if (sync.account == null) return L10n.text('Connect your Google Account in Settings › Google Drive first.');
    return null;
  }

  @override
  void initState() {
    super.initState();
    _sync?.addListener(_changed);
  }

  @override
  void dispose() {
    _sync?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _back() => setState(() {
    _confirming = false;
    _acknowledged.clear();
  });

  Future<void> _run() async {
    final choice = _choice;
    if (choice == null) return;
    setState(() => _working = true);
    try {
      switch (choice) {
        case DeleteAllDataChoice.startFresh:
          await widget.backups.startFresh();
          unawaited(HapticFeedback.heavyImpact());
          // The cover asking to reopen TEGNAL takes over from here.
          if (mounted) Navigator.of(context).pop();
        case DeleteAllDataChoice.eraseDrive:
          final sync = _sync!;
          sync.enabled = false;
          await widget.backups.eraseDrive();
          sync.forgetDriveData();
          unawaited(HapticFeedback.heavyImpact());
          if (mounted) setState(() => _erased = true);
      }
    } on Object catch (error) {
      if (!mounted) return;
      await showCupertinoDialog<void>(
        context: context,
        builder: (context) => TegnalAlertDialog(
          title: Text(L10n.text('Unable to Delete')),
          content: Text(error is BackupError ? error.message : '$error'),
          actions: [CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('OK')))],
        ),
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    final red = SystemColors.red.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final showsBack = _confirming && !_erased && !_working;
    final bar = SizedBox(
      height: 76,
      width: double.infinity,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (!_erased)
            ExcludeSemantics(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (index, reached) in [true, _confirming].indexed) ...[
                    if (index > 0) const SizedBox(width: 6),
                    Container(
                      width: 28,
                      height: 4,
                      decoration: ShapeDecoration(color: reached ? red : secondary.withValues(alpha: 0.25), shape: const StadiumBorder()),
                    ),
                  ],
                ],
              ),
            ),
          if (showsBack)
            Positioned(
              left: 16,
              child: Semantics(
                button: true,
                label: L10n.text('Back'),
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _back,
                  child: Glass.circle(
                    elevated: true,
                    child: SizedBox.square(dimension: 44, child: Icon(CupertinoIcons.chevron_left, size: 22, color: label)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return PopScope(
      canPop: !_working && (!_confirming || _erased),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_working && _confirming) _back();
      },
      child: Semantics(
        identifier: 'deleteAll',
        container: true,
        child: Column(
          children: [
            Expanded(
              child: ScrollEdgeSheet(
                bar: bar,
                child: ListView(
                  controller: widget.controller,
                  padding: const EdgeInsets.fromLTRB(24, 76, 24, 24),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: ReadableWidth.form.value),
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 250),
                          child: KeyedSubtree(
                            key: ValueKey((_erased, _confirming)),
                            child: _erased
                                ? _erasedPage(context)
                                : _confirming
                                ? _confirmPage(context)
                                : _choosePage(context),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _keepBar(context),
          ],
        ),
      ),
    );
  }

  /// "Keep My Data", or "Done" once Google Drive was erased: the prominent way out on every page.
  Widget _keepBar(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final enabled = !_working;
    return ColoredBox(
      color: FormColors.background.resolveFrom(context),
      child: Padding(
        padding: EdgeInsets.fromLTRB(24, 12, 24, 12 + MediaQuery.paddingOf(context).bottom),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: ReadableWidth.form.value),
            child: Semantics(
              identifier: 'deleteAll.keep',
              button: true,
              enabled: enabled,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: enabled ? () => Navigator.of(context).pop() : null,
                child: Opacity(
                  opacity: enabled ? 1 : 0.4,
                  child: Container(
                    height: 50,
                    alignment: Alignment.center,
                    decoration: ShapeDecoration(color: tint, shape: const StadiumBorder()),
                    child: Text(
                      L10n.text(_erased ? 'Done' : 'Keep My Data'),
                      style: TegnalType.style(17, weight: FontWeight.w600, color: const Color(0xFFFFFFFF)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _title(BuildContext context, String text) => Text(
    text,
    style: TegnalType.style(34, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
  );

  Widget _card(BuildContext context, List<Widget> children, {double inset = 56}) {
    final separator = TegnalColors.separator.resolveFrom(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: ShapeDecoration(
        color: FormColors.row.resolveFrom(context),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(20)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, child) in children.indexed) ...[
            if (index > 0)
              Container(
                height: 0.5,
                margin: EdgeInsets.only(left: inset),
                color: separator,
              ),
            child,
          ],
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, IconData icon, CupertinoDynamicColor tint) => Container(
    width: 30,
    height: 30,
    alignment: Alignment.center,
    decoration: ShapeDecoration(
      color: tint.resolveFrom(context),
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(8)),
    ),
    child: Icon(icon, size: 18, color: const Color(0xFFFFFFFF)),
  );

  // MARK: Step 1 — choose

  Widget _choosePage(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final unavailable = _driveUnavailable;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(CupertinoIcons.trash_circle_fill, size: 56, color: SystemColors.red.resolveFrom(context)),
        const SizedBox(height: 20),
        _title(context, L10n.text('Delete All Data')),
        const SizedBox(height: 20),
        Text(L10n.text('Choose what to delete. Nothing is deleted until you confirm on the next page.'), style: TegnalType.style(17, color: secondary)),
        const SizedBox(height: 20),
        _option(
          context,
          DeleteAllDataChoice.startFresh,
          icon: CupertinoIcons.arrow_counterclockwise,
          tint: SystemColors.orange,
          title: L10n.text('Start Fresh'),
          summary: L10n.text(
            _sync != null && _sync!.isConfigured
                ? 'Empties your libraries, folders and settings on this device and starts Google Drive Sync again from the empty library. Your data as it is now is saved first as a backup kept longer.'
                : 'Empties your libraries, folders and settings on this device. Your data as it is now is saved first as a backup kept longer.',
          ),
        ),
        const SizedBox(height: 20),
        _option(
          context,
          DeleteAllDataChoice.eraseDrive,
          icon: CupertinoIcons.cloud_fill,
          tint: SystemColors.red,
          title: L10n.text('Delete All Google Drive Data'),
          summary: L10n.text(
            'Deletes everything TEGNAL keeps in Google Drive: the synced library, taste history and the automatic backups of every device. The data on this device stays.',
          ),
          unavailable: unavailable,
        ),
        const SizedBox(height: 20),
        Text(
          L10n.text('Downloaded works, covers and caches are not part of either. Delete them in Downloads and Image Cache.'),
          style: TegnalType.style(13, color: secondary),
        ),
        const SizedBox(height: 12),
        Semantics(
          identifier: 'deleteAll.continue',
          button: true,
          enabled: _choice != null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _choice == null ? null : () => setState(() => _confirming = true),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Center(
                child: Text(L10n.text('Continue'), style: TegnalType.style(13, color: _choice == null ? secondary.withValues(alpha: 0.5) : secondary)),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _option(
    BuildContext context,
    DeleteAllDataChoice value, {
    required IconData icon,
    required CupertinoDynamicColor tint,
    required String title,
    required String summary,
    String? unavailable,
  }) {
    final selected = _choice == value;
    final enabled = unavailable == null;
    final color = tint.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Semantics(
      identifier: 'deleteAll.${value.name}',
      button: true,
      selected: selected,
      enabled: enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled
            ? () => setState(() {
                _choice = value;
                _acknowledged.clear();
              })
            : null,
        child: Opacity(
          opacity: enabled ? 1 : 0.5,
          child: Container(
            padding: const EdgeInsets.all(18),
            decoration: ShapeDecoration(
              color: FormColors.row.resolveFrom(context),
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: selected ? color : const Color(0x00000000), width: 2),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _tile(context, icon, tint),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                      ),
                      const SizedBox(height: 4),
                      Text(summary, style: TegnalType.style(15, color: secondary)),
                      if (unavailable != null) ...[
                        const SizedBox(height: 6),
                        Text(unavailable, style: TegnalType.style(13, color: SystemColors.orange.resolveFrom(context))),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(selected ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle, size: 22, color: selected ? color : secondary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // MARK: Step 2 — what happens, acknowledge, hold

  List<_Effect> _effects(DeleteAllDataChoice choice) {
    final hasDrive = _sync != null && _sync!.isConfigured;
    switch (choice) {
      case DeleteAllDataChoice.startFresh:
        return [
          _Effect(
            CupertinoIcons.clock_fill,
            SystemColors.green,
            'Your Data Is Backed Up First',
            'A backup of everything as it is now is made and kept longer. Restore it from Automatic Backups any time.',
          ),
          _Effect(
            CupertinoIcons.tray_fill,
            SystemColors.orange,
            'This Device Starts Empty',
            'Saved works and images, folders, notes, challenges, taste history and settings are emptied. Sign-ins, downloaded works, covers and caches stay.',
          ),
          if (_syncOn)
            _Effect(
              CupertinoIcons.device_phone_portrait,
              SystemColors.red,
              'Your Other Devices Start Empty Too',
              'Google Drive Sync starts again from the empty library, so devices syncing with it are emptied as well. The taste history in Google Drive is deleted.',
              // docs/features/library-data-safety.md, rule 4.
              more: 'Each device asks before removing many items.',
            ),
          if (hasDrive)
            _Effect(CupertinoIcons.cloud_fill, SystemColors.blue, 'Backups in Google Drive Stay', 'Automatic backups in Google Drive are not deleted.'),
          _Effect(
            CupertinoIcons.arrow_clockwise,
            SystemColors.gray,
            'TEGNAL Opens Again to Finish',
            'Nothing changes until you close TEGNAL completely and open it again. Until then you can cancel.',
          ),
        ];
      case DeleteAllDataChoice.eraseDrive:
        return [
          _Effect(
            CupertinoIcons.cloud_fill,
            SystemColors.red,
            'Everything in Google Drive Is Deleted',
            'The synced library, taste history and the automatic backups of every device on this Google Account. This can’t be undone.',
          ),
          _Effect(
            CupertinoIcons.device_phone_portrait,
            SystemColors.green,
            'This Device Keeps Its Data',
            'Your libraries, settings and the backups on this device stay as they are.',
          ),
          _Effect(
            CupertinoIcons.arrow_2_circlepath,
            SystemColors.orange,
            'Google Drive Sync Turns Off',
            'Google Drive Sync and Keep in Google Drive are turned off on this device, so nothing is sent to Google Drive again until you turn them on.',
          ),
          _Effect(
            CupertinoIcons.rectangle_on_rectangle,
            SystemColors.orange,
            'Turn It Off on Other Devices First',
            'A device that still syncs sends its library back to Google Drive. Turn Google Drive Sync off there before deleting.',
          ),
        ];
    }
  }

  List<String> _acknowledgments(DeleteAllDataChoice choice) => switch (choice) {
    DeleteAllDataChoice.startFresh => [
      'I understand the libraries and settings on this device will be emptied.',
      if (_syncOn) 'I understand my other devices syncing with this library will be emptied too.',
      'I understand I can restore the backup kept longer from Automatic Backups.',
    ],
    DeleteAllDataChoice.eraseDrive => [
      'I understand everything TEGNAL keeps in Google Drive, backups included, will be deleted for good.',
      'I understand Google Drive Sync will be turned off on this device.',
    ],
  };

  Widget _confirmPage(BuildContext context) {
    final choice = _choice ?? DeleteAllDataChoice.startFresh;
    final fresh = choice == DeleteAllDataChoice.startFresh;
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final red = SystemColors.red.resolveFrom(context);
    final checks = _acknowledgments(choice);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          fresh ? CupertinoIcons.arrow_counterclockwise_circle_fill : CupertinoIcons.cloud_fill,
          size: 52,
          color: (fresh ? SystemColors.orange : SystemColors.red).resolveFrom(context),
        ),
        const SizedBox(height: 20),
        _title(context, L10n.text(fresh ? 'Start Fresh?' : 'Delete All Google Drive Data?')),
        const SizedBox(height: 20),
        _card(context, [
          for (final effect in _effects(choice))
            MergeSemantics(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ExcludeSemantics(child: _tile(context, effect.icon, effect.tint)),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            L10n.text(effect.title),
                            style: TegnalType.style(17, weight: FontWeight.w600, color: label),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            [L10n.text(effect.detail), if (effect.more case final more?) L10n.text(more)].join(' '),
                            style: TegnalType.style(15, color: secondary),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ]),
        const SizedBox(height: 20),
        Text(L10n.text('Check each item to continue.'), style: TegnalType.style(13, color: secondary)),
        const SizedBox(height: 8),
        _card(context, inset: 50, [
          for (final text in checks)
            Semantics(
              identifier: 'deleteAll.ack',
              button: true,
              selected: _acknowledged.contains(text),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _acknowledged.contains(text) ? _acknowledged.remove(text) : _acknowledged.add(text)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        _acknowledged.contains(text) ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle,
                        size: 24,
                        color: _acknowledged.contains(text) ? red : secondary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(L10n.text(text), style: TegnalType.style(17, color: label)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ]),
        if (_acknowledged.length == checks.length) ...[
          const SizedBox(height: 20),
          Text(
            L10n.text('Touch and hold the button for %@ seconds. Letting go early cancels.', ['${DeleteAllDataView.holdSeconds}']),
            style: TegnalType.style(15, color: secondary),
          ),
          const SizedBox(height: 20),
          if (_working)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 18),
              child: Center(child: CupertinoActivityIndicator()),
            )
          else
            HoldToConfirmButton(
              title: L10n.text(fresh ? 'Hold to Start Fresh' : 'Hold to Delete'),
              confirmTitle: L10n.text(fresh ? 'Start Fresh' : 'Delete'),
              identifier: 'deleteAll.hold',
              duration: const Duration(seconds: DeleteAllDataView.holdSeconds),
              onConfirmed: _run,
            ),
        ],
      ],
    );
  }

  Widget _erasedPage(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(CupertinoIcons.checkmark_circle_fill, size: 56, color: SystemColors.green.resolveFrom(context)),
        const SizedBox(height: 20),
        _title(context, L10n.text('Google Drive Data Deleted')),
        const SizedBox(height: 20),
        Semantics(
          identifier: 'deleteAll.erased',
          child: Text(
            L10n.text(
              'Everything TEGNAL kept in Google Drive was deleted. Google Drive may take a while to free the space. Your data on this device is unchanged, and Google Drive Sync is off.',
            ),
            style: TegnalType.style(17, color: secondary),
          ),
        ),
      ],
    );
  }
}

/// Fills over [duration] while pressed and acts only when the press lasts the whole time. TalkBack and switch
/// access activate it rather than hold it: they confirm in an alert instead.
class HoldToConfirmButton extends StatefulWidget {
  const HoldToConfirmButton({
    super.key,
    required this.title,
    required this.confirmTitle,
    required this.onConfirmed,
    this.identifier,
    this.duration = const Duration(seconds: 5),
  });
  final String title;

  /// The destructive button of the alert used instead of holding.
  final String confirmTitle;
  final String? identifier;
  final Duration duration;
  final VoidCallback onConfirmed;

  @override
  State<HoldToConfirmButton> createState() => _HoldToConfirmButtonState();
}

class _HoldToConfirmButtonState extends State<HoldToConfirmButton> with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(vsync: this, duration: widget.duration)..addStatusListener(_status);
  Offset? _start;
  bool _pressing = false;

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  void _status(AnimationStatus status) {
    if (status != AnimationStatus.completed || !_pressing) return;
    _pressing = false;
    _start = null;
    setState(() {});
    _progress.value = 0;
    widget.onConfirmed();
  }

  void _down(PointerDownEvent event) {
    _start = event.position;
    setState(() => _pressing = true);
    unawaited(HapticFeedback.lightImpact());
    _progress.forward(from: 0);
  }

  void _release() {
    if (!_pressing) return;
    _start = null;
    setState(() => _pressing = false);
    _progress.animateBack(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  void _move(PointerMoveEvent event) {
    final start = _start;
    if (start != null && (event.position - start).distance > 40) _release();
  }

  Future<void> _confirm() async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(widget.title),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(widget.confirmTitle)),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    if (confirmed == true && mounted) widget.onConfirmed();
  }

  @override
  Widget build(BuildContext context) {
    final red = SystemColors.red.resolveFrom(context);
    return Semantics(
      identifier: widget.identifier,
      button: true,
      label: widget.title,
      excludeSemantics: true,
      onTap: _confirm,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: (_) => _release(),
        onPointerCancel: (_) => _release(),
        child: ClipPath(
          clipper: const ShapeBorderClipper(shape: StadiumBorder()),
          child: AnimatedBuilder(
            animation: _progress,
            builder: (context, _) => CustomPaint(
              painter: _HoldFill(progress: _progress.value, color: red),
              child: SizedBox(
                height: 60,
                width: double.infinity,
                child: Center(
                  child: Text(
                    _pressing ? L10n.text('Keep Holding…') : widget.title,
                    style: TegnalType.style(17, weight: FontWeight.w600, color: red),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HoldFill extends CustomPainter {
  const _HoldFill({required this.progress, required this.color});
  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = color.withValues(alpha: 0.12));
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width * progress, size.height), Paint()..color = color.withValues(alpha: 0.3));
  }

  @override
  bool shouldRepaint(_HoldFill old) => old.progress != progress || old.color != color;
}
