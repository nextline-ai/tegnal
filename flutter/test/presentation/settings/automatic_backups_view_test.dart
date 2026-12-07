import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/backup/automatic_backups.dart';
import 'package:tegnal/core/backup/backup_retention.dart';
import 'package:tegnal/core/backup/update_backup.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/sync/library_drive_sync.dart';
import 'package:tegnal/presentation/settings/automatic_backups_view.dart';

import '../../core/backup/backup_test_support.dart';
import '../../core/sync/library_drive_sync_test.dart' show FakeBackend, FakeDrive;

/// The backup engine does real file work, which the test clock does not wait for: give it real time.
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var attempt = 0; attempt < 100 && !done(); attempt++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
  expect(done(), isTrue);
}

/// A library with one backup from before an update (data from 1.5.1, made by 1.6.0).
/// [now] is the engine's clock; the rows measure each backup's age on it too.
Future<({AutomaticBackups model, BackupFixture fixture, (AppDatabase, BooruStore) library})> _seeded(
  WidgetTester tester, {
  DateTime Function()? now,
}) async {
  final fixture = BackupFixture(addTearDown, now: now);
  late final (AppDatabase, BooruStore) library;
  late final AutomaticBackups model;
  await tester.runAsync(() async {
    fixture.makeLibrary([1]);
    fixture.store.values[UpdateBackup.lastVersionKey] = '1.5.1';
    fixture.store.values[UpdateBackup.lastBuildKey] = '44';
    await UpdateBackup.runAtLaunch(fixture.setup);
    library = fixture.openLibrary();
    model = AutomaticBackups(setup: fixture.setup, databases: () => fixture.openDatabases(library));
    await model.afterLaunch();
  });
  addTearDown(() => fixture.closeLibrary(library));
  expect(model.items, hasLength(1));
  return (model: model, fixture: fixture, library: library);
}

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(1206, 2622);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.bySemanticsIdentifier('backups.menu').first);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the list shows each backup with its data version, the kept-longer mark and the total size', (tester) async {
    _phone(tester);
    final seeded = await _seeded(tester);
    final model = seeded.model;
    await tester.pumpWidget(CupertinoApp(home: AutomaticBackupsView(backups: model, hasDrive: false)));
    await _until(tester, () => !model.isWorking);

    final item = model.items.single;
    expect(find.text('Automatic Backups'), findsOneWidget);
    expect(find.textContaining('Before the update to 1.6.0 · '), findsOneWidget, reason: 'With how long ago it was made');
    expect(find.text('Data from 1.5.1 · ${AutomaticBackupText.size(item.size)}'), findsOneWidget);
    expect(find.text('Kept longer'), findsOneWidget);
    expect(find.text('Always kept'), findsNothing, reason: 'Nothing is always kept unless chosen');
    expect(find.text('${AutomaticBackupText.size(item.size)} of 100 MB'), findsOneWidget);
    expect(find.text('From another device'), findsNothing, reason: 'This device made it');
    expect(find.text('Keep in Google Drive'), findsNothing, reason: 'No Drive sync in this app: no switch and no footer');
    expect(find.textContaining('Google Drive'), findsNothing);
  });

  testWidgets('with Drive but no sign-in the switch is disabled and the footer says why', (tester) async {
    _phone(tester);
    final seeded = await _seeded(tester);
    await tester.pumpWidget(CupertinoApp(home: AutomaticBackupsView(backups: seeded.model, hasDrive: true)));
    await _until(tester, () => !seeded.model.isWorking);
    expect(find.text('Keep in Google Drive'), findsOneWidget);
    expect(find.text('Google Drive is not available. Backups stay on this device until it is.'), findsOneWidget);
    // A tap on a disabled switch changes nothing.
    await tester.tap(find.bySemanticsIdentifier('backups.keepInDrive'));
    await tester.pumpAndSettle();
    expect(seeded.model.keepInDrive, isTrue);
  });

  testWidgets('Back Up Now adds a row', (tester) async {
    _phone(tester);
    // A clock that stands still while the backup does its real file work, which can take over a second in a busy
    // full run: on the real clock the new row then read "1 second ago".
    var clock = DateTime(2026, 12, 6, 12);
    final seeded = await _seeded(tester, now: () => clock);
    final model = seeded.model;
    await tester.pumpWidget(CupertinoApp(home: AutomaticBackupsView(backups: model, hasDrive: false)));
    await _until(tester, () => !model.isWorking);
    expect(find.textContaining('Manual backup'), findsNothing);

    clock = clock.add(const Duration(minutes: 5));
    await tester.tap(find.text('Back Up Now'));
    await _until(tester, () => model.items.length == 2 && !model.isWorking);
    expect(find.text('Manual backup · 0 seconds ago'), findsOneWidget);
    expect(find.text('Kept longer'), findsNWidgets(2), reason: 'The newest backup and the newest before an update are kept longer');
  });

  testWidgets('Restore asks first, says it is not merged, and cancelling changes nothing', (tester) async {
    _phone(tester);
    final seeded = await _seeded(tester);
    final model = seeded.model;
    await tester.pumpWidget(CupertinoApp(home: AutomaticBackupsView(backups: model, hasDrive: false)));
    await _until(tester, () => !model.isWorking);

    await _openMenu(tester);
    expect(find.text('Export to File'), findsOneWidget);
    expect(find.text('Delete…'), findsOneWidget);
    await tester.tap(find.text('Restore…'));
    await tester.pumpAndSettle();
    expect(find.text('Restore This Backup?'), findsOneWidget);
    expect(find.textContaining('It is not merged with what you have now.'), findsOneWidget);
    expect(find.textContaining('TEGNAL has to be closed and opened again to finish.'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Restore This Backup?'), findsNothing);
    expect(model.pendingRestore, isNull);
    expect(model.items, hasLength(1), reason: 'No safety backup was made');
  });

  testWidgets('the restore question says what the other devices do, by whether library sync is on', (tester) async {
    // docs/features/library-data-safety.md, rule 3.
    _phone(tester);
    final seeded = await _seeded(tester);
    final model = seeded.model;
    final preferences = AppPreferences.memory();
    final sync = LibraryDriveSync(
      backend: FakeBackend(FakeDrive()),
      database: AppDatabase.inMemory(preferences: preferences),
      booru: BooruStore.inMemory(preferences: preferences),
      defaults: preferences.defaults,
      booruDefaults: preferences.booruDefaults,
      directory: seeded.fixture.setup.syncRecords,
    );
    await tester.pumpWidget(CupertinoApp(home: AutomaticBackupsView(backups: model, hasDrive: true, sync: sync)));
    await _until(tester, () => !model.isWorking);
    for (final on in [true, false]) {
      sync.enabled = on;
      await _openMenu(tester);
      await tester.tap(find.text('Restore…'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Library sync is on, so your other devices follow the restored library too: what it lacks is removed there as well. Each device asks before removing many items.',
        ),
        on ? findsOneWidget : findsNothing,
      );
      expect(
        find.textContaining('Library sync is off, so your other devices are not changed. Turning sync on later merges the libraries.'),
        on ? findsNothing : findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    }
    expect(model.pendingRestore, isNull);
  });

  testWidgets('a backup chosen to always keep moves outside the limit, and deleting it warns more strongly', (tester) async {
    _phone(tester);
    final seeded = await _seeded(tester);
    final model = seeded.model;
    await tester.pumpWidget(CupertinoApp(home: AutomaticBackupsView(backups: model, hasDrive: false)));
    await _until(tester, () => !model.isWorking);
    expect(model.items.single.keep, BackupKeep.long);
    expect(find.text('Always Kept, Outside the Limit'), findsNothing);

    await _openMenu(tester);
    await tester.tap(find.text('Keeping'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Always Keep'));
    await _until(tester, () => model.items.single.keep == BackupKeep.always && !model.isWorking);
    expect(model.items.single.choice, BackupKeepChoice.always);
    expect(find.text('Always kept'), findsOneWidget);
    expect(find.text('Always Kept'), findsOneWidget, reason: 'Its own section');
    expect(find.text('Always Kept, Outside the Limit'), findsOneWidget);
    expect(find.text('${AutomaticBackupText.size(0)} of 100 MB'), findsOneWidget, reason: 'It no longer counts toward the limit');
    expect(find.textContaining('are outside the 100 MB limit and are never removed by TEGNAL'), findsOneWidget);

    await _openMenu(tester);
    await tester.tap(find.text('Delete…'));
    await tester.pumpAndSettle();
    expect(find.text('Delete an Always-Kept Backup?'), findsOneWidget);
    expect(find.textContaining('you can no longer go back to this point'), findsOneWidget);
    expect(find.text('Delete Anyway'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(model.items, hasLength(1));

    await _openMenu(tester);
    await tester.tap(find.text('Delete…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete Anyway'));
    await _until(tester, () => model.items.isEmpty && !model.isWorking);
    expect(find.text('No backups yet. One is made automatically every 3 days and before each update.'), findsOneWidget);
  });

  testWidgets('a failed update backup is shown with its date and version and can be dismissed', (tester) async {
    _phone(tester);
    final seeded = await _seeded(tester);
    final model = seeded.model;
    await tester.runAsync(() async {
      await UpdateBackup.recordFailure(seeded.fixture.setup, 'it failed');
      await model.refresh();
    });
    await tester.pumpWidget(CupertinoApp(home: AutomaticBackupsView(backups: model, hasDrive: false)));
    await _until(tester, () => !model.isWorking);
    expect(find.textContaining('A backup could not be completed on'), findsOneWidget);
    expect(find.textContaining('(TEGNAL 1.6.0)'), findsOneWidget);

    await tester.tap(find.text('Dismiss'));
    await _until(tester, () => model.lastFailure == null);
    expect(find.textContaining('A backup could not be completed on'), findsNothing);
  });

  testWidgets('a pending restore covers the app, cannot be backed out of, and Cancel Restore removes it', (tester) async {
    _phone(tester);
    final seeded = await _seeded(tester);
    final model = seeded.model;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      CupertinoApp(
        navigatorKey: navigator,
        builder: (context, child) => PendingRestoreGate(backups: model, navigatorKey: navigator, child: child!),
        home: AutomaticBackupsView(backups: model, hasDrive: false),
      ),
    );
    await _until(tester, () => !model.isWorking);
    expect(find.text('Restore Is Ready'), findsNothing);

    await _openMenu(tester);
    await tester.tap(find.text('Restore…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore'));
    await _until(tester, () => model.pendingRestore != null && !model.isWorking);

    expect(find.text('Restore Is Ready'), findsOneWidget);
    expect(find.text('Data from 1.5.1'), findsOneWidget);
    expect(find.text('Close TEGNAL completely, then open it again. The restore finishes while it starts.'), findsOneWidget);
    expect(find.text('Cancel Restore'), findsOneWidget);

    // The back button and gesture do nothing.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Restore Is Ready'), findsOneWidget);

    await tester.tap(find.text('Cancel Restore'));
    await tester.pumpAndSettle();
    expect(model.pendingRestore, isNull);
    expect(find.text('Restore Is Ready'), findsNothing);
    expect(find.text('Automatic Backups'), findsOneWidget);
  });
}
