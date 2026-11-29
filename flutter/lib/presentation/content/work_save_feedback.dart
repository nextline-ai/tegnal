import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/support/l10n.dart';
import '../../core/taste/taste_models.dart';
import '../design/app_sheet.dart';
import '../design/system_colors.dart';
import '../library/add_work_sheet.dart';
import '../design/tegnal_theme.dart';
import 'content_bookmark.dart';
import '../design/announce.dart';

OverlayEntry? _current;
Timer? _timer;

/// `workSaveFeedback`: a capsule notice at the bottom with the result's icon and message,
/// played with the native haptic and dismissed after its duration. A new comic save offers
/// Change Folder, which opens the folders and then confirms where the work went.
///
/// [pickFolder] lets a newly saved image change folder the same way.
void showWorkSaveFeedback(
  BuildContext context,
  WorkSaveFeedback feedback, {
  BookmarkSession? session,
  double? bottom,
  Future<String?> Function(BuildContext context)? pickFolder,
}) {
  switch (feedback.result.haptic) {
    case WorkSaveHaptic.success:
      HapticFeedback.mediumImpact();
    case WorkSaveHaptic.selection:
      HapticFeedback.selectionClick();
    case WorkSaveHaptic.error:
      HapticFeedback.heavyImpact();
  }
  announce(context, feedback.message);
  _timer?.cancel();
  _current?.remove();
  final overlay = Overlay.of(context, rootOverlay: true);
  final navigator = Navigator.of(context, rootNavigator: true);
  final id = feedback.galleryID;
  VoidCallback? changeFolder;
  if (id != null && session != null) {
    changeFolder = () async {
      _timer?.cancel();
      _current?.remove();
      _current = null;
      String? filed;
      await showAppSheet<void>(
        navigator.context,
        grabber: true,
        builder: (context, controller) => WorkFolderSheet(
          database: session.database,
          galleryID: id,
          savedFolders: session.savedFolders,
          scrollController: controller,
          filed: (folder) => filed = folder,
        ),
      );
      // The screen that saved the work shows where it went.
      if (filed != null && context.mounted) {
        showWorkSaveFeedback(
          context,
          WorkSaveFeedback(feedback.result, galleryID: id, folder: filed),
          session: session,
          bottom: bottom,
        );
      }
    };
  }
  if (pickFolder != null && feedback.result == const WorkSaveResult.added(TasteMode.booru)) {
    changeFolder = () async {
      _timer?.cancel();
      _current?.remove();
      _current = null;
      final filed = await pickFolder(navigator.context);
      if (filed != null && context.mounted) {
        showWorkSaveFeedback(
          context,
          WorkSaveFeedback(feedback.result, folder: filed),
          bottom: bottom,
          pickFolder: pickFolder,
        );
      }
    };
  }
  final entry = OverlayEntry(
    builder: (context) => _Notice(feedback: feedback, changeFolder: changeFolder, bottom: bottom),
  );
  _current = entry;
  overlay.insert(entry);
  // Longer while it offers Change Folder.
  _timer = Timer(changeFolder != null ? const Duration(seconds: 5) : feedback.duration, () {
    if (_current == entry) {
      entry.remove();
      _current = null;
    }
  });
}

/// A notice drawn as a save's notice, for a library with its own wording (video mode): its icon,
/// message and, while a video's folder can still be chosen, Change Folder.
void showCapsuleNotice(
  BuildContext context, {
  required IconData icon,
  required Color color,
  required String message,
  VoidCallback? changeFolder,
  double? bottom,
  HapticFeedbackKind haptic = HapticFeedbackKind.success,
}) {
  switch (haptic) {
    case HapticFeedbackKind.success:
      HapticFeedback.mediumImpact();
    case HapticFeedbackKind.selection:
      HapticFeedback.selectionClick();
  }
  announce(context, message);
  _timer?.cancel();
  _current?.remove();
  final overlay = Overlay.of(context, rootOverlay: true);
  late final OverlayEntry entry;
  VoidCallback? change;
  if (changeFolder != null) {
    change = () {
      _timer?.cancel();
      if (_current == entry) {
        entry.remove();
        _current = null;
      }
      changeFolder();
    };
  }
  entry = OverlayEntry(
    builder: (context) => _NoticeCapsule(icon: icon, color: color, message: message, changeFolder: change, bottom: bottom),
  );
  _current = entry;
  overlay.insert(entry);
  _timer = Timer(Duration(seconds: changeFolder != null ? 5 : 3), () {
    if (_current == entry) {
      entry.remove();
      _current = null;
    }
  });
}

enum HapticFeedbackKind { success, selection }

class _Notice extends StatelessWidget {
  const _Notice({required this.feedback, this.changeFolder, this.bottom});
  final WorkSaveFeedback feedback;
  final VoidCallback? changeFolder;

  /// Inside a tab the notice sits above the tab bar; the reader has none.
  final double? bottom;

  IconData get _icon => switch (feedback.result.icon) {
    'bookmark.fill' => CupertinoIcons.bookmark_fill,
    'bookmark.slash' => CupertinoIcons.bookmark,
    'heart.fill' => CupertinoIcons.heart_fill,
    'heart.slash' => CupertinoIcons.heart_slash,
    _ => CupertinoIcons.exclamationmark_circle,
  };

  Color _color(BuildContext context) => switch (feedback.result.color) {
    WorkSaveColor.yellow => SystemColors.yellow.resolveFrom(context),
    WorkSaveColor.pink => SystemColors.pink.resolveFrom(context),
    WorkSaveColor.secondary => TegnalColors.secondaryLabel.resolveFrom(context),
    WorkSaveColor.orange => SystemColors.orange.resolveFrom(context),
  };

  @override
  Widget build(BuildContext context) =>
      _NoticeCapsule(icon: _icon, color: _color(context), message: feedback.message, changeFolder: changeFolder, bottom: bottom);
}

class _NoticeCapsule extends StatelessWidget {
  const _NoticeCapsule({required this.icon, required this.color, required this.message, this.changeFolder, this.bottom});
  final IconData icon;
  final Color color;
  final String message;
  final VoidCallback? changeFolder;
  final double? bottom;

  @override
  Widget build(BuildContext context) {
    final dark = CupertinoTheme.brightnessOf(context) == Brightness.dark;
    return Positioned(
      left: 16,
      right: 16,
      // Above the home indicator's 34 pt as on iOS, even where immersive Android reports no inset.
      bottom: bottom ?? 16 + math.max(MediaQuery.paddingOf(context).bottom, 34),
      child: IgnorePointer(
        ignoring: changeFolder == null,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          builder: (context, value, child) => Opacity(
            opacity: value,
            child: Transform.scale(scale: 0.96 + 0.04 * value, child: child),
          ),
          child: Center(
            child: Semantics(
              liveRegion: true,
              label: message,
              child: DecoratedBox(
                decoration: const ShapeDecoration(
                  shape: StadiumBorder(),
                  shadows: [BoxShadow(color: Color(0x1F000000), blurRadius: 16, offset: Offset(0, 3))],
                ),
                child: ClipPath(
                  clipper: const ShapeBorderClipper(shape: StadiumBorder()),
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                      color: dark ? const Color(0xCC2C2C2E) : const Color(0xD9F2F2F7),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 17, color: color),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              message,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                            ),
                          ),
                          if (changeFolder != null) ...[
                            const SizedBox(width: 12),
                            GestureDetector(
                              onTap: changeFolder,
                              child: Text(
                                L10n.text('Change Folder'),
                                style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.tint.resolveFrom(context)),
                              ),
                            ),
                          ],
                        ],
                      ),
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
}
