// Viewer gesture tests from native-ios/TEGNALTests/ReaderUXTests.swift (`WeeklyHabitsTests`
// viewer gesture tests, `testPageGesturesFollowTheirActionsAndReachVoiceOver`) and
// UpdateBackupTests (`testViewerGesturesComeBackWithARestore…`).

import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/backup/backup_preferences.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/reader_models.dart';
import 'package:tegnal/presentation/content/reader_pager.dart';

void main() {
  test('viewer gestures keep today’s behavior until changed', () {
    final store = MemoryPreferences();
    expect(ViewerGesture.hold.action(defaults: store), ViewerAction.bookmark);
    expect(ViewerGesture.doubleTap.action(defaults: store), ViewerAction.zoom);
    expect(ViewerGesture.twoFingerTap.action(defaults: store), ViewerAction.none);
    expect(ViewerGesture.hold.action(booru: true, defaults: store), ViewerAction.favorite);
    // Someone who turned Double Tap to Zoom off before keeps quick taps.
    store.set(ReaderPreferences.doubleTapZoomKey, false);
    expect(ViewerGesture.doubleTap.action(defaults: store), ViewerAction.none);
    expect(ViewerGesture.customActions(defaults: store).map((item) => item.$2), [ViewerAction.bookmark]);
  });

  test('viewer gesture choices follow each mode', () {
    final store = MemoryPreferences();
    ViewerGesture.hold.choose(ViewerAction.share, defaults: store);
    ViewerGesture.twoFingerTap.choose(ViewerAction.details, defaults: store);
    expect(ViewerGesture.hold.action(defaults: store), ViewerAction.share);
    expect(ViewerGesture.customActions(defaults: store).map((item) => item.$2), [ViewerAction.share, ViewerAction.details]);
    store.set(ViewerGesture.hold.key, 'zoom');
    expect(ViewerGesture.hold.action(defaults: store), ViewerAction.bookmark, reason: 'Only a double tap can zoom');
    store.set(ViewerGesture.twoFingerTap.key, 'favorite');
    expect(ViewerGesture.twoFingerTap.action(defaults: store), ViewerAction.none, reason: 'Comics have no favorites');
    store.set(ViewerGesture.hold.key, 'previews');
    expect(ViewerGesture.hold.action(booru: true, defaults: store), ViewerAction.favorite, reason: 'Images have no page previews');
    expect(ViewerGesture.doubleTap.choices().first, ViewerAction.zoom);
  });

  test('the double tap choice keeps the older switch in step and reset restores the defaults', () {
    final store = MemoryPreferences();
    ViewerGesture.doubleTap.choose(ViewerAction.none, defaults: store);
    expect(store.boolean(ReaderPreferences.doubleTapZoomKey), false);
    ViewerGesture.doubleTap.choose(ViewerAction.bookmark, defaults: store);
    expect(store.boolean(ReaderPreferences.doubleTapZoomKey), true);
    expect(ViewerGesture.doubleTap.action(defaults: store), ViewerAction.bookmark);
    ReaderPreferenceReset.reset(booru: false, defaults: store);
    for (final gesture in ViewerGesture.values) {
      expect(gesture.action(defaults: store), gesture.standard());
    }
  });

  test('viewer gestures survive a backup and an older backup gives the defaults', () {
    final store = MemoryPreferences();
    final older = BackupPreferences.decode(BackupPreferences.encode({'reader.rtl': true}))!;
    ViewerGesture.hold.choose(ViewerAction.share, defaults: store);
    ViewerGesture.doubleTap.choose(ViewerAction.details, defaults: store);
    final saved = BackupPreferences.decode(
      BackupPreferences.encode({
        for (final gesture in ViewerGesture.values) gesture.key: ?store.string(gesture.key),
        ReaderPreferences.doubleTapZoomKey: store.boolean(ReaderPreferences.doubleTapZoomKey)!,
      }),
    )!;
    final restored = MemoryPreferences();
    saved.forEach(restored.set);
    expect(ViewerGesture.hold.action(defaults: restored), ViewerAction.share);
    expect(ViewerGesture.doubleTap.action(defaults: restored), ViewerAction.details);
    final fromOlder = MemoryPreferences();
    older.forEach(fromOlder.set);
    for (final gesture in ViewerGesture.values) {
      expect(gesture.action(defaults: fromOlder), gesture.standard());
    }
  });

  group('pages', () {
    late ui.Image image;
    setUp(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(const ui.Rect.fromLTWH(0, 0, 40, 60), ui.Paint());
      image = await recorder.endRecording().toImage(40, 60);
      ReaderPreferences.defaults.remove(ViewerGesture.hold.key);
      ReaderPreferences.defaults.remove(ViewerGesture.doubleTap.key);
      ReaderPreferences.defaults.remove(ViewerGesture.twoFingerTap.key);
      ReaderPreferences.defaults.remove(ReaderPreferences.doubleTapZoomKey);
    });

    Widget page(List<ViewerGesture> performed) => CupertinoApp(
      home: ZoomablePageView(image: image, tap: (_) {}, gesture: performed.add, onZoomChanged: (_) {}),
    );

    testWidgets('a hold does what it is given, and two quick fingers tap without pinching', (tester) async {
      final performed = <ViewerGesture>[];
      ViewerGesture.twoFingerTap.choose(ViewerAction.details);
      await tester.pumpWidget(page(performed));
      await tester.longPress(find.byType(ZoomablePageView));
      expect(performed, [ViewerGesture.hold]);

      final center = tester.getCenter(find.byType(ZoomablePageView));
      final first = await tester.startGesture(center - const Offset(30, 0), pointer: 7);
      final second = await tester.startGesture(center + const Offset(30, 0), pointer: 8);
      await tester.pump(const Duration(milliseconds: 80));
      await first.up();
      await second.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(performed, [ViewerGesture.hold, ViewerGesture.twoFingerTap]);

      // A pinch is not a tap.
      final a = await tester.startGesture(center - const Offset(30, 0), pointer: 9);
      final b = await tester.startGesture(center + const Offset(30, 0), pointer: 10);
      await a.moveBy(const Offset(-60, 0));
      await b.moveBy(const Offset(60, 0));
      await a.up();
      await b.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(performed, [ViewerGesture.hold, ViewerGesture.twoFingerTap]);
      ViewerGesture.reset();
    });

    testWidgets('a double tap given an action reports it instead of zooming, and TalkBack gets each action', (tester) async {
      final handle = tester.ensureSemantics();
      final performed = <ViewerGesture>[];
      ViewerGesture.doubleTap.choose(ViewerAction.share);
      await tester.pumpWidget(page(performed));
      final center = tester.getCenter(find.byType(ZoomablePageView));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(performed, [ViewerGesture.doubleTap]);

      final semantics = tester.getSemantics(find.byWidgetPredicate((widget) => widget is Semantics && widget.properties.customSemanticsActions != null).first);
      final labels = semantics.getSemanticsData().customSemanticsActionIds?.map((id) => CustomSemanticsAction.getAction(id)?.label).toList();
      expect(labels, containsAll([ViewerAction.bookmark.title, ViewerAction.share.title]));
      handle.dispose();
      ViewerGesture.reset();
      ReaderPreferences.defaults.remove(ReaderPreferences.doubleTapZoomKey);
    });
  });
}
