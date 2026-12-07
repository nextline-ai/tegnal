import 'dart:io';

import 'package:flutter/services.dart';

import 'app_platform.dart';
import 'document_files.dart';
import 'privacy_settings.dart' show AppAway;

/// The system share sheet (`MainActivity`'s `share` and `shareImage`), and what a computer does instead: it has no share
/// sheet, so text goes to the clipboard and a picture is saved where the person chooses.
abstract final class AppShare {
  static const _screen = MethodChannel('work.nextline.tegnal/screen');

  /// Shares [text], usually an address. True when it was copied to the clipboard instead (a computer, or a phone without a
  /// share sheet), so the caller can say it was copied.
  static Future<bool> text(String text) async {
    if (!AppPlatform.isDesktop) {
      try {
        await AppAway.run(() => _screen.invokeMethod<void>('share', {'text': text}));
        return false;
      } on Object {
        // No share sheet: the clipboard below.
      }
    }
    await Clipboard.setData(ClipboardData(text: text));
    return true;
  }

  /// Shares the picture in [file] (in the cache's `shared` folder, the only one the phone offers to other apps). A computer
  /// asks where to save it under the file's own name. False when the person cancelled the save.
  static Future<bool> image(File file, {required String title, String mimeType = 'image/png'}) async {
    if (AppPlatform.isDesktop) {
      return const DocumentFiles().createDocument(name: file.uri.pathSegments.last, source: file, mimeType: mimeType);
    }
    await AppAway.run(() => _screen.invokeMethod<void>('shareImage', {'path': file.path, 'title': title}));
    return true;
  }
}
