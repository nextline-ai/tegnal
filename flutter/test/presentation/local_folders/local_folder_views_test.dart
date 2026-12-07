import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/local_folders/local_folder_files.dart';
import 'package:tegnal/core/local_folders/local_folders.dart';
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/local_folders/local_folder_views.dart';
import 'package:tegnal/presentation/navigation/app_state.dart';
import 'package:tegnal/presentation/settings/website_setup.dart';

import '../../core/content/content_test_support.dart';
import '../../core/local_folders/local_folders_test.dart' show png;

/// The folder screens of `LocalFolderViews.swift`: a connected folder's settings page and the
/// setup screen's folder button.
void main() {
  late Directory root;

  setUp(() {
    resetContent();
    LocalFolders.files = const DirectoryFiles();
    root = Directory.systemTemp.createTempSync('local-folder-views-');
    File('${root.path}/Work/1.png')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(png(8, 8));
  });

  tearDown(() => root.deleteSync(recursive: true));

  testWidgets('a folder’s settings show where it is and what it holds, and removing asks first', (tester) async {
    tester.view.physicalSize = const Size(1800, 2622);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final folder = (await tester.runAsync(() => LocalFolders.add(location: root.path, name: 'Comics', kind: LocalFolderKind.comics)))!;
    var removed = false;
    await tester.pumpWidget(
      CupertinoApp(
        home: LocalFolderSettingsPage(folderID: folder.id, remove: () => removed = true),
      ),
    );
    // The folder is read off the test's clock.
    for (var turn = 0; turn < 20 && find.text(L10n.text('Works')).evaluate().isEmpty; turn++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    expect(find.text(root.path), findsOneWidget);
    expect(find.text(L10n.text('Works')), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.byKey(const Key('folder.settings.name')), findsOneWidget, reason: 'A comics folder can be renamed');

    await tester.tap(find.byKey(const Key('folder.settings.remove')));
    await tester.pumpAndSettle();
    expect(find.text(L10n.text('Remove this folder from TEGNAL?')), findsOneWidget);
    await tester.tap(find.byKey(const Key('folder.settings.confirmRemove')));
    await tester.pumpAndSettle();
    expect(removed, isTrue);
    LocalFolders.remove(folder.id);
  });

  testWidgets('the comics setup screen offers a folder on this device', (tester) async {
    tester.view.physicalSize = const Size(1800, 2622);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final content = ContentEnvironment(browserPreferences: MemoryPreferences());
    await tester.pumpWidget(
      CupertinoApp(
        home: WebsiteSetupView(content: content, state: AppState(), folderKind: LocalFolderKind.comics),
      ),
    );
    expect(find.byKey(const Key('setup.connectFolder')), findsOneWidget);
    expect(find.text(L10n.text('Comics you already have: each folder of images is read as one work.')), findsOneWidget);
  });
}
