import 'dart:io';

import 'package:flutter/foundation.dart';

/// What the platform the app runs on can do. The phone apps carry a web view, Google sign-in,
/// on-device translation and Android's own network stack; the Windows and Linux builds do not,
/// so the screens that depend on them stay out of the way there. A macOS build, used only to
/// check the desktop layout, counts as desktop too.
abstract final class AppPlatform {
  static bool get isDesktop => switch (defaultTargetPlatform) {
    TargetPlatform.windows || TargetPlatform.linux || TargetPlatform.macOS => true,
    _ => false,
  };

  /// Hidden browser pages, the embedded browser, site sign-in and client validation.
  static bool get hasWebView => !isDesktop;

  /// Google Drive sync: the phone signs in with Google's own SDK, a computer through the browser
  /// (`DesktopGoogleAuth`). Either way it stays switched off until the build carries its OAuth client IDs
  /// (`--dart-define-from-file=.env.drive.json`).
  static bool get hasDriveSync => true;

  /// ML Kit text recognition and translation run only on the phone. AI (Claude) translation reads a page's balloons
  /// with the same on-device recognizer and comic text models before the server translates them, so it, its settings
  /// and the translated titles in lists go with it.
  static bool get hasImageTranslation => !isDesktop;

  /// Censor finds what to cover with ONNX models that Android's own runtime runs (`CensorDetector.kt`). Without it
  /// every picture would stay blurred, so the Censor settings stay out of the way.
  static bool get hasCensorModels => !isDesktop;

  /// The floating video window is Android's picture-in-picture; a computer's player is already a window of its own.
  static bool get hasPictureInPicture => !isDesktop;

  /// Google Play's in-app rating prompt. The Microsoft Store's needs code of its own on Windows and Flathub has none, so
  /// a computer never asks.
  static bool get hasStoreReview => !isDesktop;
}

/// The computer's time zone, as an IANA name where the system keeps one (Linux and macOS);
/// otherwise its abbreviation, or UTC when the clock runs on it. Taste statistics only need to
/// know whether days end at local midnight.
Future<String?> desktopTimeZone() async {
  try {
    final timezone = File('/etc/timezone');
    if (await timezone.exists()) {
      final name = (await timezone.readAsString()).trim();
      if (name.isNotEmpty) return name;
    }
    final link = Link('/etc/localtime');
    if (await link.exists()) {
      final target = await link.target();
      final marker = target.indexOf('zoneinfo/');
      if (marker >= 0) return target.substring(marker + 'zoneinfo/'.length);
    }
  } on Object {
    // Windows keeps neither file.
  }
  final now = DateTime.now();
  return now.timeZoneOffset == Duration.zero ? 'UTC' : now.timeZoneName;
}
