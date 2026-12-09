import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/app/app_notice.dart';
import 'package:tegnal/core/chat/chat_client.dart';

void main() {
  AppNotice notice(Map<String, Object?> ranges) => AppNotice.decode(
    utf8.encode(
      jsonEncode({
        'format': AppNotice.format,
        'schemaVersion': 1,
        'id': 'update-37',
        'level': 'recommended',
        'title': {'en': 'Update'},
        'message': {'en': 'A new version is out.'},
        ...ranges,
      }),
    ),
  );

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('a notice for Android builds is not shown on Windows or Linux, which share the build numbers', () {
    final android = notice({
      'android': {'below': 37},
    });
    expect(android.appliesTo(36), isTrue);
    for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
      debugDefaultTargetPlatformOverride = platform;
      expect(android.appliesTo(36), isFalse, reason: '$platform');
    }
  });

  test('each computer reads its own range and goes to its own store', () {
    final desktop = notice({
      'windows': {'below': 37},
      'linux': {'below': 37, 'url': 'https://flathub.org/apps/work.nextline.tegnal'},
    });
    expect(desktop.appliesTo(36), isFalse, reason: 'Nothing for Android');
    expect(AppNotice.storeURL, contains('play.google.com'));

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(desktop.appliesTo(36), isTrue);
    expect(desktop.store, startsWith('ms-windows-store://pdp/?PFN=25333DEAUM.TEGNAL_'));

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(desktop.appliesTo(36), isTrue);
    expect(desktop.appliesTo(37), isFalse);
    expect(desktop.store, 'https://flathub.org/apps/work.nextline.tegnal');
  });

  test('the chat server is told the platform the app runs on', () {
    ChatClient.build = 36;
    expect(ChatClient.clientTag, 'android/36');
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(ChatClient.clientTag, 'windows/36');
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(ChatClient.clientTag, 'linux/36');
  });
}
