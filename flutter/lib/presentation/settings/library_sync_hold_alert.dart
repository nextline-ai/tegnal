import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/content/content_environment.dart';
import '../../core/support/l10n.dart';
import '../../core/sync/library_drive_sync.dart';
import '../design/alert_dialog.dart';
import '../home/home_stage.dart';

/// `LibrarySyncHoldAlert`: asks before a large removal goes through library sync
/// (docs/features/library-data-safety.md, rule 4). Nothing is applied or sent through Google Drive until it is
/// answered. Shown over the app once onboarding is done and the home scene is not covering the screen.
class LibrarySyncHoldGate extends StatefulWidget {
  const LibrarySyncHoldGate({super.key, required this.sync, required this.content, required this.child, this.backUp});
  final LibraryDriveSync? sync;
  final ContentEnvironment content;

  /// Back Up Now, run before "Remove Them".
  final Future<void> Function()? backUp;
  final Widget child;

  /// The alert for [hold]; returns the answer chosen.
  static Future<LibrarySyncAnswer?> show(BuildContext context, LibrarySyncHold hold, {void Function(BuildContext dialog)? opened}) {
    final incoming = hold.kind == LibrarySyncHoldKind.incoming;
    return showCupertinoDialog<LibrarySyncAnswer>(
      context: context,
      builder: (dialog) {
        opened?.call(dialog);
        CupertinoDialogAction action(LibrarySyncAnswer answer, String title, {bool destructive = false}) => CupertinoDialogAction(
          isDestructiveAction: destructive,
          isDefaultAction: !destructive,
          onPressed: () => Navigator.pop(dialog, answer),
          child: Text(L10n.text(title)),
        );
        return TegnalAlertDialog(
          title: Text(L10n.text(incoming ? 'Items Removed on Another Device' : 'Many Items Are Missing')),
          content: Text(
            incoming
                ? L10n.text(
                    'Another device removed %@ saved items that are still on this device. Remove them here too? A backup is made first. Keep Mine brings them back on every device.',
                    ['${hold.count}'],
                  )
                : L10n.text(
                    '%@ saved items are missing from this device since the last sync. Remove them on your other devices too, or bring them back here?',
                    ['${hold.count}'],
                  ),
          ),
          actions: incoming
              ? [action(LibrarySyncAnswer.removeThem, 'Remove Them', destructive: true), action(LibrarySyncAnswer.keepMine, 'Keep Mine')]
              : [
                  action(LibrarySyncAnswer.removeOnOtherDevices, 'Remove on Other Devices', destructive: true),
                  action(LibrarySyncAnswer.bringThemBack, 'Bring Them Back'),
                ],
        );
      },
    );
  }

  @override
  State<LibrarySyncHoldGate> createState() => _LibrarySyncHoldGateState();
}

class _LibrarySyncHoldGateState extends State<LibrarySyncHoldGate> {
  /// The alert on screen, so it goes when the hold does (sync turned off, say).
  BuildContext? _dialog;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    widget.sync?.addListener(_check);
    HomeStage.shared.addListener(_check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    widget.sync?.removeListener(_check);
    HomeStage.shared.removeListener(_check);
    super.dispose();
  }

  Future<void> _check() async {
    final sync = widget.sync;
    if (!mounted || sync == null) return;
    final hold = sync.hold;
    if (hold == null) {
      final dialog = _dialog;
      if (dialog != null && dialog.mounted) Navigator.pop(dialog);
      return;
    }
    if (_asking || !widget.content.isOnboardingCompleted || HomeStage.shared.coversScreen) return;
    _asking = true;
    final answer = await LibrarySyncHoldGate.show(context, hold, opened: (dialog) => _dialog = dialog);
    _dialog = null;
    // A pass while the backup is made may stop again; that is asked once this answer has run.
    if (answer != null) await sync.answer(answer, backUp: widget.backUp);
    _asking = false;
    if (answer != null) await _check();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
