import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/support/app_platform.dart';
import 'package:tegnal/core/support/app_share.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('the phone keeps its web view, Drive sync and translation', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(AppPlatform.isDesktop, isFalse);
    expect(AppPlatform.hasWebView, isTrue);
    expect(AppPlatform.hasDriveSync, isTrue);
    expect(AppPlatform.hasImageTranslation, isTrue);
    expect(AppPlatform.hasCensorModels, isTrue);
    expect(AppPlatform.hasPictureInPicture, isTrue);
    expect(AppPlatform.hasStoreReview, isTrue);
  });

  test('Windows and Linux leave out what needs the phone, but keep Drive sync', () {
    for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
      debugDefaultTargetPlatformOverride = platform;
      expect(AppPlatform.isDesktop, isTrue, reason: '$platform');
      expect(AppPlatform.hasWebView, isFalse, reason: '$platform');
      expect(AppPlatform.hasDriveSync, isTrue, reason: '$platform');
      expect(AppPlatform.hasImageTranslation, isFalse, reason: '$platform');
      expect(AppPlatform.hasCensorModels, isFalse, reason: '$platform');
      expect(AppPlatform.hasPictureInPicture, isFalse, reason: '$platform');
      expect(AppPlatform.hasStoreReview, isFalse, reason: '$platform');
    }
  });

  testWidgets('a computer copies what the phone would share', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    String? copied;
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('work.nextline.tegnal/screen'), (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('work.nextline.tegnal/screen'), null);
    });
    expect(await AppShare.text('https://example.com/post/1'), isTrue);
    expect(copied, 'https://example.com/post/1');
    expect(calls, isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the phone shares through its share sheet', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final calls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('work.nextline.tegnal/screen'), (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('work.nextline.tegnal/screen'), null));
    expect(await AppShare.text('hello'), isFalse);
    expect(calls, ['share']);
    // AppAway's timer.
    await tester.pump(const Duration(seconds: 2));
    debugDefaultTargetPlatformOverride = null;
  });
}
