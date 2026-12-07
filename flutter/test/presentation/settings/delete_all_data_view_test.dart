import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/backup/automatic_backups.dart';
import 'package:tegnal/core/backup/backup_vault.dart';
import 'package:tegnal/core/backup/update_backup.dart';
import 'package:tegnal/core/booru/booru_store.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/cover_queue.dart';
import 'package:tegnal/core/storage/app_database.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/sync/library_drive_sync.dart';
import 'package:tegnal/presentation/settings/delete_all_data_view.dart';
import 'package:tegnal/presentation/settings/library_management_view.dart';

import '../../core/backup/backup_test_support.dart';
import '../../core/sync/library_drive_sync_test.dart' show FakeBackend, FakeDrive;

/// The app's Drive folder for the backup vault: files and folders in memory.
class _Drive implements DriveBackend, DriveBackupFiles {
  final files = <String, (String, Uint8List)>{};
  final folders = <String, String>{};

  @override
  bool get isConfigured => true;
  @override
  Future<DriveAccount?> restore({DriveAccount? known}) async => const DriveAccount(id: 'a', email: 'a@example.com');
  @override
  Future<DriveAccount> connect() async => const DriveAccount(id: 'a', email: 'a@example.com');
  @override
  Future<void> disconnect() async {}
  @override
  Future<String> folder() async => 'folder';
  @override
  Future<List<DriveFile>> documents(String folder) async => [];
  @override
  Future<Uint8List> download(String fileID) async => files[fileID]!.$2;
  @override
  Future<String> upload(String folder, String name, Uint8List data, {String? fileID}) => uploadBackup(folder, name, data, fileID: fileID);
  @override
  Future<List<DriveFile>> backupFiles(String folder) async => [];
  @override
  Future<List<DriveFile>> backupKeepFiles(String folder) async => [];
  @override
  Future<List<DriveFile>> contents(String folder) async => [
    for (final MapEntry(:key, value: (name, data)) in files.entries) DriveFile(id: key, name: name, size: data.length, modified: ''),
    for (final MapEntry(:key, value: name) in folders.entries) DriveFile(id: key, name: name, size: 0, modified: '', isFolder: true),
  ];
  @override
  Future<String> uploadBackup(String folder, String name, Uint8List data, {String? fileID}) async {
    final id = fileID ?? 'file-${files.length + 1}';
    files[id] = (name, data);
    return id;
  }

  @override
  Future<void> deleteFile(String fileID) async {
    files.remove(fileID);
    folders.remove(fileID);
  }
}

/// The backup engine does real file work, which the test clock does not wait for: give it real time.
/// A spinner shows meanwhile, so the frames are pumped one by one rather than settled.
Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var attempt = 0; attempt < 100 && !done(); attempt++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue);
}

/// Brings a row of the sheet into view, then taps it.
Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Delete All Data opens from Library Management and walks to the hold button; holding starts fresh', (tester) async {
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final fixture = BackupFixture(addTearDown);
    late final (AppDatabase, BooruStore) library;
    late final AutomaticBackups model;
    await tester.runAsync(() async {
      library = fixture.openLibrary();
      library.$1.upsertWork(galleryId: 1, title: 'One');
      model = AutomaticBackups(setup: fixture.setup, databases: () => fixture.openDatabases(library));
    });
    addTearDown(() => fixture.closeLibrary(library));
    final content = ContentEnvironment(browserPreferences: MemoryPreferences());
    final context = LibraryManagementContext(
      database: library.$1,
      images: library.$2,
      content: content,
      coverQueue: CoverQueue.disabled(database: library.$1, source: content.source),
      backups: model,
    );
    await tester.pumpWidget(CupertinoApp(home: LibraryManagementView(library: context)));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.bySemanticsIdentifier('settings.deleteAllData'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('Start over with an empty library. Your data as it is now is backed up first.'), findsOneWidget, reason: 'No Drive in this build');
    await tester.tap(find.bySemanticsIdentifier('settings.deleteAllData'));
    await tester.pumpAndSettle();

    // Step 1: nothing chosen, Continue does nothing; Google Drive cannot be chosen here.
    expect(find.text('Keep My Data'), findsOneWidget);
    expect(find.text('Google Drive is not available in this version of TEGNAL.'), findsOneWidget);
    await _tap(tester, find.bySemanticsIdentifier('deleteAll.continue'));
    expect(find.text('Start Fresh?'), findsNothing);
    await _tap(tester, find.bySemanticsIdentifier('deleteAll.eraseDrive'));
    await _tap(tester, find.bySemanticsIdentifier('deleteAll.continue'));
    expect(find.text('Delete All Google Drive Data?'), findsNothing, reason: 'The unavailable option is not chosen');

    await _tap(tester, find.bySemanticsIdentifier('deleteAll.startFresh'));
    await _tap(tester, find.bySemanticsIdentifier('deleteAll.continue'));

    // Step 2: the effects, then each acknowledgment before the hold button shows.
    expect(find.text('Start Fresh?'), findsOneWidget);
    expect(find.text('Your Data Is Backed Up First'), findsOneWidget);
    expect(find.text('Your Other Devices Start Empty Too'), findsNothing, reason: 'Library sync is off');
    final acks = find.bySemanticsIdentifier('deleteAll.ack');
    expect(acks, findsNWidgets(2));
    expect(find.bySemanticsIdentifier('deleteAll.hold'), findsNothing);
    await _tap(tester, acks.at(0));
    expect(find.bySemanticsIdentifier('deleteAll.hold'), findsNothing);
    await _tap(tester, acks.at(1));
    final hold = find.bySemanticsIdentifier('deleteAll.hold');
    await tester.ensureVisible(hold);
    await tester.pumpAndSettle();
    expect(find.text('Hold to Start Fresh'), findsOneWidget);

    // Letting go early cancels.
    var gesture = await tester.startGesture(tester.getCenter(hold));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Keep Holding…'), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(model.pendingRestore, isNull);

    // Holding the whole time starts fresh, and the sheet closes for the cover to take over.
    gesture = await tester.startGesture(tester.getCenter(hold));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(model.isWorking, isFalse, reason: 'Four seconds are not enough');
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));
    await _until(tester, () => model.pendingRestore != null && !model.isWorking);
    await gesture.up();
    await _until(tester, () => find.text('Keep My Data').evaluate().isEmpty);
    await tester.pumpAndSettle();
    expect(model.pendingRestore?.isFreshStart, isTrue);
    expect(model.items.single.kind.name, 'manual');
    expect(find.text('Keep My Data'), findsNothing);
    expect(UpdateBackup.pendingRestore(fixture.setup)?.name, UpdateBackup.freshStartName);
  });

  testWidgets('Delete All Google Drive Data turns sync off, empties Drive and drops the sync ledger', (tester) async {
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final fixture = BackupFixture(addTearDown);
    final ledgers = Directory('${fixture.root.path}/drive-sync');
    final preferences = AppPreferences.memory();
    late final (AppDatabase, BooruStore) library;
    late final AutomaticBackups model;
    late final LibraryDriveSync sync;
    final drive = _Drive()
      ..folders['taste'] = 'TasteSync'
      ..files['doc'] = ('library-abc.json', Uint8List.fromList([1]))
      ..files['backup'] = ('tegnal_backup.tegnalbackup', Uint8List.fromList([2]));
    await tester.runAsync(() async {
      library = fixture.openLibrary();
      model = AutomaticBackups(
        setup: fixture.setup,
        databases: () => fixture.openDatabases(library),
        drive: DriveBackupVault(backend: drive, isSignedIn: () => true),
      );
      sync = LibraryDriveSync(
        backend: FakeBackend(FakeDrive()),
        database: AppDatabase.inMemory(preferences: preferences),
        booru: BooruStore.inMemory(preferences: preferences),
        defaults: preferences.defaults,
        booruDefaults: preferences.booruDefaults,
        directory: ledgers,
      );
      expect(await sync.connect(), isNull);
    });
    addTearDown(() => fixture.closeLibrary(library));
    expect(sync.enabled, isTrue);
    // One record per device (docs/features/library-data-safety.md, rule 1), no longer one per Google account.
    expect(File('${ledgers.path}/library-ledger.json').existsSync(), isTrue, reason: 'The first pass wrote the sync record');

    await tester.pumpWidget(
      CupertinoApp(
        home: DeleteAllDataView(backups: model, sync: sync),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Google Drive is not available in this version of TEGNAL.'), findsNothing);
    await _tap(tester, find.bySemanticsIdentifier('deleteAll.eraseDrive'));
    await _tap(tester, find.bySemanticsIdentifier('deleteAll.continue'));
    expect(find.text('Delete All Google Drive Data?'), findsOneWidget);
    expect(find.text('Google Drive Sync Turns Off'), findsOneWidget);
    for (final ack in find.bySemanticsIdentifier('deleteAll.ack').evaluate().toList().indexed) {
      await _tap(tester, find.bySemanticsIdentifier('deleteAll.ack').at(ack.$1));
    }
    final hold = find.bySemanticsIdentifier('deleteAll.hold');
    await tester.ensureVisible(hold);
    await tester.pumpAndSettle();
    expect(find.text('Hold to Delete'), findsOneWidget);
    final gesture = await tester.startGesture(tester.getCenter(hold));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 100));
    await _until(tester, () => find.bySemanticsIdentifier('deleteAll.erased').evaluate().isNotEmpty);
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('Google Drive Data Deleted'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget, reason: 'Keep My Data becomes Done');
    expect(drive.files, isEmpty);
    expect(drive.folders, isEmpty);
    expect(sync.enabled, isFalse);
    expect(model.keepInDrive, isFalse);
    expect(File('${ledgers.path}/library-ledger.json').existsSync(), isFalse, reason: 'Turning sync on later joins from what this device holds');
    expect(File('${ledgers.path}/installation').existsSync(), isTrue, reason: 'This installation keeps its ID');
  });
}
