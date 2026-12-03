import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/content/manga_urls.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/sync/library_drive_sync.dart';
import 'package:tegnal/presentation/design/tegnal_theme.dart';
import 'package:tegnal/presentation/settings/backup_reminder.dart';
import 'package:tegnal/presentation/settings/drive_suggestion.dart';

import '../../core/sync/library_drive_sync_test.dart' show FakeBackend, FakeDrive;

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('backup-reminder-');
    DriveSuggestionGate.askedThisLaunch = false;
    ContentPreferences.defaults = MemoryPreferences();
    // A week and a day since the reminder last showed.
    BackupReminder.shown(now: DateTime.now().subtract(const Duration(days: 8)));
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<(AppDatabase, LibraryDriveSync)> pump(WidgetTester tester, {required bool connected}) async {
    final preferences = AppPreferences.memory();
    final database = AppDatabase.inMemory(preferences: preferences);
    final images = BooruStore.inMemory(preferences: preferences);
    database.upsertWork(galleryId: 1, title: 'One');
    final drive = LibraryDriveSync(
      backend: FakeBackend(FakeDrive()),
      database: database,
      booru: images,
      defaults: preferences.defaults,
      booruDefaults: preferences.booruDefaults,
      directory: root,
    );
    if (connected) preferences.defaults.set(LibraryDriveSync.connectedKey, true);
    await tester.pumpWidget(
      CupertinoApp(
        theme: tegnalTheme(Brightness.light),
        home: BackupReminderGate(
          database: database,
          images: images,
          sync: drive,
          child: const CupertinoPageScaffold(child: SizedBox()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (database, drive);
  }

  testWidgets('without Google Drive the weekly reminder shows the Google Drive page', (tester) async {
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await pump(tester, connected: false);
    expect(find.byKey(const Key('drive.invitation')), findsOneWidget, reason: 'The same page onboarding shows');
    expect(find.text('Back Up Your Library'), findsNothing);
    expect(BackupReminder.isDue(), isFalse, reason: 'Shown counts as this week\'s reminder');
  });

  testWidgets('with Google Drive connected the weekly reminder asks for a backup file', (tester) async {
    await pump(tester, connected: true);
    expect(find.byKey(const Key('drive.invitation')), findsNothing);
    expect(find.text('Back Up Your Library'), findsOneWidget);
  });
}
