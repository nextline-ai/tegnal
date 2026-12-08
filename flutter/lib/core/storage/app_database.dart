import 'dart:io';

import '../../domain/models.dart';
import '../content/manga_urls.dart';
import '../support/l10n.dart';
import '../support/preferences.dart';
import '../support/sql_database.dart';
import '../support/swift_json.dart';
import '../taste/taste_models.dart';
import '../taste/taste_store.dart';
import 'app_storage.dart';
import 'folder_palette.dart';
import 'local_thumbnail_cache.dart';
import 'folder_arrangement.dart';
import 'folder_rules.dart';
import 'work_query.dart';
import '../support/privacy_settings.dart';

enum FolderDeletionReason { containsWorks, downloadsContainsWorks, unfiledContainsWorks, defaultSaveFolder }

class FolderDeletionError implements Exception {
  const FolderDeletionError() : reason = FolderDeletionReason.containsWorks;

  /// `downloadsContainsWorks`: Downloads goes only when empty.
  const FolderDeletionError.downloadsContainsWorks() : reason = FolderDeletionReason.downloadsContainsWorks;

  /// Unfiled with works goes only once another folder is the default save folder.
  const FolderDeletionError.unfiledContainsWorks() : reason = FolderDeletionReason.unfiledContainsWorks;

  /// The default save folder stays until another is chosen.
  const FolderDeletionError.defaultSaveFolder() : reason = FolderDeletionReason.defaultSaveFolder;
  final FolderDeletionReason reason;
  bool get downloads => reason == FolderDeletionReason.downloadsContainsWorks;

  String get errorDescription => L10n.text(switch (reason) {
    FolderDeletionReason.containsWorks => 'Move or remove the works in Uncategorized before deleting it.',
    FolderDeletionReason.downloadsContainsWorks => 'Move or remove the works in Downloads before deleting it.',
    FolderDeletionReason.unfiledContainsWorks =>
      'To delete Unfiled while it holds works, first choose another Default Save Folder in Settings. Its works then move there.',
    FolderDeletionReason.defaultSaveFolder => "This is your Default Save Folder. Choose another one in Settings before deleting it.",
  });

  /// What a screen shows when it prints the error.
  @override
  String toString() => errorDescription;
}

/// The comics library. Same tables, columns and migration names as the native `memo.sqlite`.
class AppDatabase implements SmartFolderLibrary {
  AppDatabase(this.dbWriter, {required this.preferences}) {
    migrator.migrate(dbWriter);
  }

  final SqlDatabase dbWriter;
  final AppPreferences preferences;

  /// Fires after every committed write; library screens fetch again on each one, as
  /// GRDB's `ValueObservation` re-runs their queries natively.
  Stream<int> get changes => dbWriter.changes;

  /// How many writes have committed, for comparing whether a fetched snapshot is current.
  int get revision => dbWriter.revision;

  static AppDatabase open({String? path, required AppPreferences preferences}) {
    final file = SqlDatabase.open(path ?? AppStorage.localDbPath);
    try {
      final database = AppDatabase(file, preferences: preferences);
      database._repairOrphanWorks();
      return database;
    } catch (_) {
      // A file that cannot be brought up to date is let go: Windows cannot replace or delete a file still open,
      // and a restore that fails here rolls back by deleting it.
      file.close();
      rethrow;
    }
  }

  static AppDatabase inMemory({AppPreferences? preferences}) {
    final database = AppDatabase(SqlDatabase.inMemory(), preferences: preferences ?? AppPreferences.memory());
    database._repairOrphanWorks();
    return database;
  }

  /// The source naming comics in taste events: the configured site address.
  String get comicSource => MangaUrls.sourceIn(preferences.defaults);
  TasteItem comicItem(int galleryId, [String? tags]) => TasteItem.comic(galleryId, tags: tags, source: comicSource);

  static SqlMigrator get migrator {
    final migrator = SqlMigrator();

    migrator.registerMigration('v1_create_schema', (db) {
      db.execute('''
        CREATE TABLE IF NOT EXISTS "folders" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "name" TEXT NOT NULL UNIQUE, "description" TEXT, "color" INTEGER NOT NULL DEFAULT 4288585374, "sort_order" INTEGER NOT NULL DEFAULT 0, "created_at" TEXT NOT NULL, "source_group_id" INTEGER);
        CREATE TABLE IF NOT EXISTS "works" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "gallery_id" INTEGER NOT NULL UNIQUE, "title" TEXT, "artists" TEXT, "language" TEXT, "type" TEXT, "series" TEXT, "groups" TEXT, "tags" TEXT, "note" TEXT, "bookmarked_at" TEXT NOT NULL, "published_at" TEXT, "last_opened_at" TEXT, "updated_at" TEXT, "metadata_source" TEXT, "catalog_matched" BOOLEAN NOT NULL DEFAULT 0, "thumb_status" TEXT NOT NULL DEFAULT 'missing', "thumb_path" TEXT, "thumb_failed_at" TEXT, "thumb_page" INTEGER DEFAULT 1);
        CREATE INDEX "idx_works_bookmarked" ON "works"("bookmarked_at");
        CREATE INDEX "idx_works_gallery_id" ON "works"("gallery_id");
        CREATE TABLE IF NOT EXISTS "folder_works" ("folder_id" INTEGER NOT NULL REFERENCES "folders"("id") ON DELETE CASCADE, "work_id" INTEGER NOT NULL REFERENCES "works"("id") ON DELETE CASCADE, "added_at" TEXT NOT NULL, PRIMARY KEY ("folder_id", "work_id"));
        CREATE TABLE IF NOT EXISTS "catalog_works" ("id" INTEGER PRIMARY KEY, "title" TEXT, "type" TEXT, "language" TEXT, "artists" TEXT, "groups" TEXT, "series" TEXT, "characters" TEXT, "tags" TEXT, "published" TEXT);
        CREATE INDEX "idx_catalog_title" ON "catalog_works"("title");
        CREATE TABLE IF NOT EXISTS "artists" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "name" TEXT NOT NULL, "kind" INTEGER NOT NULL DEFAULT 0, "note" TEXT, "folder_id" INTEGER REFERENCES "folders"("id") ON DELETE SET NULL, "bookmarked_at" TEXT NOT NULL, UNIQUE ("name", "kind"));
        CREATE TABLE IF NOT EXISTS "inbox" ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "gallery_id" INTEGER NOT NULL, "raw_text" TEXT, "received_at" TEXT NOT NULL, "processed_at" TEXT);
        CREATE INDEX "idx_folder_works_work_id" ON "folder_works"("work_id");
        ''');
    });

    migrator.registerMigration('v2_thumb_page', (db) {
      if (!db.columns('works').contains('thumb_page')) db.execute('ALTER TABLE "works" ADD COLUMN "thumb_page" INTEGER DEFAULT 1');
    });

    migrator.registerMigration('v3_searches_and_sync_identity', (db) {
      db.execute('CREATE TABLE search_history (query TEXT PRIMARY KEY, used_at DOUBLE NOT NULL); CREATE TABLE saved_searches (query TEXT PRIMARY KEY);');
      db.execute('ALTER TABLE folders ADD COLUMN sync_id TEXT');
      for (final row in db.rows('SELECT id, name FROM folders')) {
        db.execute('UPDATE folders SET sync_id = ? WHERE id = ?', [row['name'] == '미분류' ? 'unsorted' : uuidString(), row['id']]);
      }
      db.execute('CREATE UNIQUE INDEX folder_sync_id ON folders(sync_id)');
    });
    migrator.registerMigration('v4_folder_order', (db) => db.execute('CREATE TABLE library_order (key TEXT PRIMARY KEY, value BLOB NOT NULL)'));
    migrator.registerMigration('v5_taste', TasteStore.migrate);
    migrator.registerMigration('v6_visual_fingerprints', VisualFingerprintStore.migrate);
    migrator.registerMigration('v7_visual_cleanup', VisualFingerprintStore.installDeletionTrigger);
    migrator.registerMigration('v8_default_folder_lifecycle', (db) {
      // Bootstrap once. Reopening an empty library must not recreate a deleted folder.
      if (db.value<int>('SELECT COUNT(*) FROM folders') == 0) unfiledFolder(db);
    });
    migrator.registerMigration(
      'v9_index_folder_works_work_id',
      (db) => db.execute('CREATE INDEX IF NOT EXISTS "idx_folder_works_work_id" ON "folder_works"("work_id")'),
    );
    migrator.registerMigration('v10_generic_import_metadata', (db) {
      final columns = db.columns('folders');
      if (columns.contains(MangaImportMetadata.groupIDKey)) return;
      final legacy = MangaImportMetadata.legacyGroupIDKey(columns);
      if (legacy != null) {
        db.execute('ALTER TABLE "folders" RENAME COLUMN "$legacy" TO "${MangaImportMetadata.groupIDKey}"');
      } else {
        db.execute('ALTER TABLE "folders" ADD COLUMN "${MangaImportMetadata.groupIDKey}" INTEGER');
      }
    });
    migrator.registerMigration('v11_folder_rule_rows', AppDatabaseFolderRules.adoptLegacyFolderRules);
    // Local only: the sync and backup table lists leave it out.
    migrator.registerMigration('v12_refresh_queue', (db) => db.execute('CREATE TABLE IF NOT EXISTS refresh_queue (gallery_id INTEGER PRIMARY KEY NOT NULL)'));
    migrator.registerMigration('v13_work_site', (db) {
      if (!db.columns('works').contains('site')) db.execute('ALTER TABLE works ADD COLUMN site TEXT');
    });
    migrator.registerMigration('v14_one_work_per_number', restoreOneWorkPerNumber, rebuildsTables: true);
    migrator.registerMigration('v15_work_page_count', (db) {
      if (!db.columns('works').contains('page_count')) db.execute('ALTER TABLE works ADD COLUMN page_count INTEGER');
    });
    // Folder colors from the earlier, quieter palette or the old color picker become the closest vivid color.
    migrator.registerMigration('v16_vivid_folder_colors', adoptFolderPalette);
    // Then the vivid colors become Apple's system colors.
    migrator.registerMigration('v17_system_folder_colors', adoptFolderPalette);
    migrator.registerMigration('v18_downloads_folder', AppDatabaseDownloads.installTrigger);
    return migrator;
  }

  /// Every supported website numbers its works the same way, so a number is one work. Test builds
  /// briefly saved a number once per website; this folds those copies into one, keeping the latest
  /// saved, and puts the tables back as they were. Other libraries are left untouched.
  static void restoreOneWorkPerNumber(SqlDatabase db) {
    if (!db.exists("SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'idx_works_identity')")) return;
    for (final galleryId in db.column<int>('SELECT gallery_id FROM works GROUP BY gallery_id HAVING COUNT(*) > 1')) {
      final ids = db.column<int>('SELECT id FROM works WHERE gallery_id = ? ORDER BY bookmarked_at DESC, id DESC', [galleryId]);
      final keeper = ids.first;
      for (final id in ids.skip(1)) {
        // The latest saved copy stays; what it lacks comes from the older ones.
        for (final column in ['title', 'artists', 'language', 'type', 'series', 'groups', 'tags', 'note', 'published_at', 'metadata_source', 'site']) {
          db.execute("UPDATE works SET $column = (SELECT $column FROM works WHERE id = ?) WHERE id = ? AND ($column IS NULL OR $column = '')", [id, keeper]);
        }
        db.execute("UPDATE works SET last_opened_at = (SELECT NULLIF(MAX(COALESCE(last_opened_at, '')), '') FROM works WHERE id IN (?, ?)) WHERE id = ?", [
          id,
          keeper,
          keeper,
        ]);
        if (db.exists("SELECT EXISTS(SELECT 1 FROM works a, works b WHERE a.id = ? AND b.id = ? AND a.thumb_status != 'ready' AND b.thumb_status = 'ready')", [
          keeper,
          id,
        ])) {
          db.execute(
            'UPDATE works SET (thumb_status, thumb_path, thumb_page, thumb_failed_at) = (SELECT thumb_status, thumb_path, thumb_page, thumb_failed_at FROM works WHERE id = ?) WHERE id = ?',
            [id, keeper],
          );
        }
        // A folder holds the work once, saved when it was last saved there.
        db.execute(
          'INSERT INTO folder_works (folder_id, work_id, added_at) SELECT folder_id, ?, added_at FROM folder_works WHERE work_id = ? '
          'ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)',
          [keeper, id],
        );
        db.execute('DELETE FROM folder_works WHERE work_id = ?', [id]);
        db.execute('INSERT OR IGNORE INTO refresh_queue (work_id) SELECT ? FROM refresh_queue WHERE work_id = ?', [keeper, id]);
        db.execute('DELETE FROM works WHERE id = ?', [id]);
      }
    }
    db.execute('DROP TRIGGER IF EXISTS remove_visual_fingerprint');
    db.execute('''
      CREATE TABLE works_restored ("id" INTEGER PRIMARY KEY AUTOINCREMENT, "gallery_id" INTEGER NOT NULL UNIQUE, "title" TEXT, "artists" TEXT, "language" TEXT, "type" TEXT, "series" TEXT, "groups" TEXT, "tags" TEXT, "note" TEXT, "bookmarked_at" TEXT NOT NULL, "published_at" TEXT, "last_opened_at" TEXT, "updated_at" TEXT, "metadata_source" TEXT, "catalog_matched" BOOLEAN NOT NULL DEFAULT 0, "thumb_status" TEXT NOT NULL DEFAULT 'missing', "thumb_path" TEXT, "thumb_failed_at" TEXT, "thumb_page" INTEGER DEFAULT 1, "site" TEXT);
      ''');
    const columns =
        'id, gallery_id, title, artists, language, type, series, groups, tags, note, bookmarked_at, published_at, last_opened_at, updated_at, metadata_source, catalog_matched, thumb_status, thumb_path, thumb_failed_at, thumb_page, site';
    db.execute('INSERT INTO works_restored ($columns) SELECT $columns FROM works');
    db.execute('DROP TABLE works');
    db.execute('ALTER TABLE works_restored RENAME TO works');
    db.execute('CREATE INDEX "idx_works_bookmarked" ON "works"("bookmarked_at")');
    db.execute('CREATE INDEX "idx_works_gallery_id" ON "works"("gallery_id")');
    VisualFingerprintStore.installDeletionTrigger(db);
    // The refresh queue names numbers again.
    db.execute('CREATE TABLE refresh_queue_numbers (gallery_id INTEGER PRIMARY KEY NOT NULL)');
    if (db.columns('refresh_queue').contains('work_id')) {
      db.execute('INSERT OR IGNORE INTO refresh_queue_numbers (gallery_id) SELECT w.gallery_id FROM refresh_queue q JOIN works w ON w.id = q.work_id');
    }
    db.execute('DROP TABLE refresh_queue');
    db.execute('ALTER TABLE refresh_queue_numbers RENAME TO refresh_queue');
  }

  // MARK: - Folders & Color Generation

  static List<int> get curatedFolderColors => FolderPalette.colors;
  static List<int> get presetColors => FolderPalette.colors;

  static int colorFromHSV({required double h, required double s, required double v}) {
    final c = v * s;
    final modH = ((h % 1.0) + 1.0) % 1.0 * 6.0;
    final x = c * (1.0 - ((modH % 2.0) - 1.0).abs());
    final m = v - c;
    final (r1, g1, b1) = switch (modH.toInt() % 6) {
      0 => (c, x, 0.0),
      1 => (x, c, 0.0),
      2 => (0.0, c, x),
      3 => (0.0, x, c),
      4 => (x, 0.0, c),
      _ => (c, 0.0, x),
    };
    int channel(double value) => _roundHalfAway((value + m) * 255.0);
    return (0xFF << 24) | (channel(r1) << 16) | (channel(g1) << 8) | channel(b1);
  }

  /// Swift's `round` rounds halves away from zero, like Dart's `round`.
  static int _roundHalfAway(double value) => value.round();

  int nextUniqueFolderColorIn(SqlDatabase db, {Set<int> excluding = const {}}) =>
      nextFolderColor(existingColors: db.column<int>('SELECT color FROM folders'), excluding: excluding);

  /// Shared by both libraries: the palette color the fewest folders use, earliest in the order first.
  static int nextFolderColor({required List<int> existingColors, Set<int> excluding = const {}}) => FolderPalette.next(existingColors, excluding: excluding);

  /// Moves every folder onto the current palette. Each color has one fixed replacement, so devices
  /// that move the same library on their own reach the same colors and sync sees no disagreement.
  static void adoptFolderPalette(SqlDatabase db) {
    final colors = db.column<int>('SELECT DISTINCT color FROM folders');
    for (final old in colors) {
      final color = FolderPalette.vivid(old);
      if (old != color) db.execute('UPDATE folders SET color = ? WHERE color = ?', [color, old]);
    }
  }

  int nextUniqueFolderColor({Set<int> excluding = const {}}) {
    try {
      return dbWriter.read((db) => nextUniqueFolderColorIn(db, excluding: excluding));
    } on Object {
      return FolderPalette.assignmentOrder.first;
    }
  }

  /// The default save folder a person chose, while it exists.
  static int? chosenSaveFolderID(SqlDatabase db, Preferences defaults) {
    final identity = LibrarySavePreferences.defaultFolderIdentity(db, defaults);
    return identity == null ? null : db.value<int>('SELECT id FROM folders WHERE sync_id = ?', [identity]);
  }

  /// Where a work in no folder goes: Unfiled, or once Unfiled was deleted for another default
  /// save folder, that folder. Unfiled is made again only when neither is there.
  static Folder unfiledFolder(SqlDatabase db, {Preferences? defaults}) {
    final existing = db.row("SELECT * FROM folders WHERE sync_id = 'unsorted' OR name = '미분류' LIMIT 1");
    if (existing != null) return Folder.fromRow(existing);
    final chosen = defaults == null ? null : chosenSaveFolderID(db, defaults);
    final chosenRow = chosen == null ? null : db.row('SELECT * FROM folders WHERE id = ?', [chosen]);
    if (chosenRow != null) return Folder.fromRow(chosenRow);
    db.execute("INSERT INTO folders (name, description, color, sort_order, created_at, sync_id) VALUES ('미분류', '기본 폴더', ?, 1, ?, 'unsorted')", [
      FolderPalette.unfiled,
      iso8601(),
    ]);
    return Folder.fromRow(db.row('SELECT * FROM folders WHERE id = ?', [db.lastInsertedRowID])!);
  }

  void _repairOrphanWorks() {
    final orphaned = dbWriter.read((db) => db.exists('SELECT EXISTS(SELECT 1 FROM works WHERE id NOT IN (SELECT work_id FROM folder_works))'));
    if (orphaned) ensureDefaultFolder();
  }

  Folder ensureDefaultFolder() => dbWriter.write((db) {
    final chosen = chosenSaveFolderID(db, preferences.defaults);
    final existing =
        db.row("SELECT * FROM folders WHERE name = '미분류' LIMIT 1") ??
        (chosen == null ? null : db.row('SELECT * FROM folders WHERE id = ?', [chosen])) ??
        db.row('SELECT * FROM folders ORDER BY sort_order ASC, id ASC LIMIT 1');
    final Folder folder;
    if (existing != null) {
      folder = Folder.fromRow(existing);
    } else {
      final now = iso8601();
      folder = Folder(name: '미분류', description: '기본 폴더', color: FolderPalette.unfiled, sortOrder: 1, createdAt: now);
      _insertFolder(folder, db);
    }

    // Link any orphan works to the default folder
    final defaultId = folder.id;
    if (defaultId != null) {
      db.execute(
        '''
        INSERT INTO folder_works (folder_id, work_id, added_at)
        SELECT ?, id, bookmarked_at FROM works
        WHERE id NOT IN (SELECT work_id FROM folder_works) ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)
        ''',
        [defaultId],
      );

      // Only Unfiled lets a work go once another folder holds it; a real folder keeps them.
      if (folder.name != '미분류') return folder;
      db.execute(
        '''
        DELETE FROM folder_works
        WHERE folder_id = ?
          AND work_id IN (SELECT work_id FROM folder_works WHERE folder_id != ?)
        ''',
        [defaultId, defaultId],
      );
    }
    return folder;
  });

  /// `Folder.insert(db)`: every persisted column, then the new row ID.
  static void _insertFolder(Folder folder, SqlDatabase db) {
    db.execute('INSERT INTO folders (id, name, description, color, sort_order, created_at, source_group_id) VALUES (?, ?, ?, ?, ?, ?, ?)', [
      folder.id,
      folder.name,
      folder.description,
      folder.color,
      folder.sortOrder,
      folder.createdAt,
      folder.sourceGroupId,
    ]);
    folder.id = db.lastInsertedRowID;
  }

  /// `Folder.save(db)`: update the row when it exists, otherwise insert it.
  static void saveFolder(Folder folder, SqlDatabase db) {
    if (folder.id != null && db.exists('SELECT EXISTS(SELECT 1 FROM folders WHERE id = ?)', [folder.id])) {
      db.execute('UPDATE folders SET name = ?, description = ?, color = ?, sort_order = ?, created_at = ?, source_group_id = ? WHERE id = ?', [
        folder.name,
        folder.description,
        folder.color,
        folder.sortOrder,
        folder.createdAt,
        folder.sourceGroupId,
        folder.id,
      ]);
    } else {
      _insertFolder(folder, db);
    }
  }

  /// The share extension's folder list has no Android counterpart yet.
  void syncFoldersToAppGroup() {}

  List<Folder> listFolders() => dbWriter.read(fetchFolders);

  /// Reused by observations so the snapshot is fetched in one read.
  static List<Folder> fetchFolders(SqlDatabase db) {
    const sql = '''
      SELECT f.*, COUNT(fw.work_id) AS work_count
      FROM folders f
      LEFT JOIN folder_works fw ON fw.folder_id = f.id
      GROUP BY f.id
      ORDER BY f.sort_order ASC, f.id ASC
      ''';
    final smart = AppDatabaseFolderRules.fetchFolderRules(db).where((rule) => rule.isActive).map((rule) => rule.folder).toSet();
    return [
      for (final row in db.rows(sql))
        Folder.fromRow(row, workCount: row['work_count'] as int)..isSmart = row['sync_id'] is String && smart.contains(row['sync_id']),
    ];
  }

  Map<int, List<Work>> folderPreviews({int limitPerFolder = 4}) => dbWriter.read((db) => fetchFolderPreviews(db, limitPerFolder: limitPerFolder));

  static Map<int, List<Work>> fetchFolderPreviews(SqlDatabase db, {int limitPerFolder = 4}) {
    const sql = '''
      WITH ranked AS (
          SELECT fw.folder_id, w.*,
                 ROW_NUMBER() OVER (
                     PARTITION BY fw.folder_id
                     ORDER BY COALESCE(NULLIF(w.bookmarked_at, ''), fw.added_at) DESC, w.id DESC
                 ) AS rn
          FROM folder_works fw
          INNER JOIN works w ON w.id = fw.work_id
      )
      SELECT * FROM ranked WHERE rn <= ?
      ''';
    final result = <int, List<Work>>{};
    for (final row in db.rows(sql, [limitPerFolder])) {
      result.putIfAbsent(row['folder_id'] as int, () => []).add(Work.fromRow(row));
    }
    return result;
  }

  Folder createFolder({required String name, String? description, int? color, int? sourceGroupId}) {
    final trimmedName = name.trim();
    final folder = dbWriter.write((db) {
      final resolvedColor = color ?? nextUniqueFolderColorIn(db);

      // 1. Check by sourceGroupId if provided
      if (sourceGroupId != null) {
        final row = db.row('SELECT * FROM folders WHERE source_group_id = ?', [sourceGroupId]);
        if (row != null) {
          final existing = Folder.fromRow(row);
          if (existing.name != trimmedName && trimmedName.isNotEmpty) {
            db.execute('UPDATE folders SET name = ? WHERE id = ?', [trimmedName, existing.id]);
            existing.name = trimmedName;
          }
          return existing;
        }
      }

      // 2. Check by name
      final named = db.row('SELECT * FROM folders WHERE name = ?', [trimmedName]);
      if (named != null) {
        final existing = Folder.fromRow(named);
        if (sourceGroupId != null && existing.sourceGroupId == null) {
          db.execute('UPDATE folders SET source_group_id = ? WHERE id = ?', [sourceGroupId, existing.id]);
          existing.sourceGroupId = sourceGroupId;
        }
        return existing;
      }

      final maxOrder = db.value<int>('SELECT MAX(sort_order) FROM folders') ?? 0;
      final newFolder = Folder(
        name: trimmedName,
        description: description,
        color: resolvedColor,
        sortOrder: maxOrder + 1,
        createdAt: iso8601(),
        sourceGroupId: sourceGroupId,
      );
      _insertFolder(newFolder, db);
      return newFolder;
    });
    syncFoldersToAppGroup();
    return folder;
  }

  /// Why a folder cannot be deleted now, or null when it can. Unfiled can go once another folder
  /// is where saves land; that folder takes its works and stays while it is the default.
  /// Downloads goes only when empty.
  FolderDeletionError? _deletionError(Folder folder, SqlDatabase db) {
    final id = folder.id;
    if (id == null) return null;
    final hasWorks = db.exists('SELECT EXISTS(SELECT 1 FROM folder_works WHERE folder_id = ?)', [id]);
    final chosen = chosenSaveFolderID(db, preferences.defaults);
    if (folder.name == '미분류') return hasWorks && (chosen == null || chosen == id) ? const FolderDeletionError.unfiledContainsWorks() : null;
    if (chosen == id) return const FolderDeletionError.defaultSaveFolder();
    if (hasWorks && AppDatabaseDownloads.folderIDIn(db, creating: false) == id) return const FolderDeletionError.downloadsContainsWorks();
    return null;
  }

  /// Asked when Delete is tapped, so every folder answers before anything is shown.
  FolderDeletionError? folderDeletionError(int id) => dbWriter.read((db) {
    final row = db.row('SELECT * FROM folders WHERE id = ?', [id]);
    return row == null ? null : _deletionError(Folder.fromRow(row), db);
  });

  void deleteFolder(int id) {
    dbWriter.write((db) {
      final row = db.row('SELECT * FROM folders WHERE id = ?', [id]);
      if (row == null) return;
      final error = _deletionError(Folder.fromRow(row), db);
      if (error != null) throw error;
      final hasWorks = db.exists('SELECT EXISTS(SELECT 1 FROM folder_works WHERE folder_id = ?)', [id]);
      final chosenID = chosenSaveFolderID(db, preferences.defaults);
      final chosen = chosenID == id ? null : chosenID;
      final identity = db.value<String>('SELECT sync_id FROM folders WHERE id = ?', [id]);
      if (identity != null) {
        db.execute('DELETE FROM library_order WHERE key IN (?, ?)', [FolderRule.keyPrefix + identity, FolderArrangement.keyPrefix + identity]);
      }
      if (!hasWorks) {
        db.execute('DELETE FROM folders WHERE id = ?', [id]);
        return;
      }
      final fallback =
          db.row("SELECT * FROM folders WHERE name = '미분류' AND id != ? LIMIT 1", [id]) ??
          (chosen == null ? null : db.row('SELECT * FROM folders WHERE id = ?', [chosen])) ??
          db.row('SELECT * FROM folders WHERE id != ? ORDER BY sort_order ASC, id ASC LIMIT 1', [id]);
      final defaultFolder = fallback != null ? Folder.fromRow(fallback) : unfiledFolder(db, defaults: preferences.defaults);
      // Works only this folder held move to Unfiled; ones another folder holds stay there.
      db.execute(
        '''
        INSERT INTO folder_works (folder_id, work_id, added_at)
        SELECT ?, fw.work_id, fw.added_at FROM folder_works fw WHERE fw.folder_id = ?
          AND NOT EXISTS (SELECT 1 FROM folder_works other WHERE other.work_id = fw.work_id AND other.folder_id != fw.folder_id)
        ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)
        ''',
        [defaultFolder.id, id],
      );
      db.execute('DELETE FROM folder_works WHERE folder_id = ?', [id]);
      db.execute('DELETE FROM folders WHERE id = ?', [id]);
    });
    syncFoldersToAppGroup();
  }

  void renameFolder(int id, String name) {
    dbWriter.write((db) => db.execute('UPDATE folders SET name = ? WHERE id = ?', [name.trim(), id]));
    syncFoldersToAppGroup();
  }

  void setFolderColor(int id, int color) {
    dbWriter.write((db) => db.execute('UPDATE folders SET color = ? WHERE id = ?', [color, id]));
    syncFoldersToAppGroup();
  }

  // MARK: - Works

  /// `withFolders` fills each work's folders, which a grid of works never shows.
  List<Work> listWorks({int? folderId, String? query, String? artist, bool withFolders = true}) =>
      dbWriter.read((db) => fetchWorks(db, folderId: folderId, query: query, artist: artist, withFolders: withFolders));

  static List<Work> fetchWorks(SqlDatabase db, {int? folderId, String? query, String? artist, bool withFolders = true}) {
    final conditions = <String>[];
    final arguments = <Object?>[];

    if (folderId != null) {
      conditions.add('w.id IN (SELECT work_id FROM folder_works WHERE folder_id = ?)');
      arguments.add(folderId);
    }
    if (artist != null && artist.isNotEmpty) {
      conditions.add('(w.artists LIKE ? OR w.groups LIKE ?)');
      arguments.addAll(['%$artist%', '%$artist%']);
    }
    if (query != null) {
      final (sql, values) = WorkQuery(query).conditions;
      if (sql.isNotEmpty) {
        conditions.add(sql);
        arguments.addAll(values);
      }
    }

    final whereClause = conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')}';
    final works = db.rows('SELECT w.* FROM works w $whereClause ORDER BY w.bookmarked_at DESC, w.id DESC', arguments).map(Work.fromRow).toList();

    // Join the same filtered works instead of binding one parameter per work.
    // Large imported libraries can exceed SQLite's parameter limit.
    if (withFolders && works.isNotEmpty) {
      final folderSql =
          '''
        SELECT fw.work_id, f.* FROM folders f
        INNER JOIN folder_works fw ON fw.folder_id = f.id
        INNER JOIN works w ON w.id = fw.work_id
        $whereClause
        ORDER BY f.sort_order ASC, f.id ASC
        ''';
      final foldersByWorkId = <int, List<Folder>>{};
      for (final row in db.rows(folderSql, arguments)) {
        foldersByWorkId.putIfAbsent(row['work_id'] as int, () => []).add(Folder.fromRow(row));
      }
      for (final work in works) {
        if (work.id != null) work.folders = foldersByWorkId[work.id] ?? [];
      }
    }
    return works;
  }

  static Work? _workRow(SqlDatabase db, int galleryId) {
    final row = db.row('SELECT * FROM works WHERE gallery_id = ?', [galleryId]);
    return row == null ? null : Work.fromRow(row);
  }

  Work? getWork(int galleryId) => dbWriter.read((db) {
    final work = _workRow(db, galleryId);
    if (work?.id != null) {
      work!.folders = db
          .rows('SELECT f.* FROM folders f INNER JOIN folder_works fw ON fw.folder_id = f.id WHERE fw.work_id = ? ORDER BY f.sort_order ASC', [work.id])
          .map(Folder.fromRow)
          .toList();
    }
    return work;
  });

  /// `Work.insert(db)`.
  static void insertWork(Work work, SqlDatabase db) {
    db.execute('INSERT INTO works (id, ${Work.columns.join(', ')}) VALUES (?${', ?' * Work.columns.length})', [work.id, ...work.columnValues]);
    work.id = db.lastInsertedRowID;
  }

  /// `Work.update(db)`.
  static void updateWork(Work work, SqlDatabase db) =>
      db.execute('UPDATE works SET ${Work.columns.map((column) => '$column = ?').join(', ')} WHERE id = ?', [...work.columnValues, work.id]);

  /// `Work.save(db)`.
  static void saveWork(Work work, SqlDatabase db) {
    if (work.id != null && db.exists('SELECT EXISTS(SELECT 1 FROM works WHERE id = ?)', [work.id])) {
      updateWork(work, db);
    } else {
      insertWork(work, db);
    }
  }

  Work upsertWork({
    required int galleryId,
    int? folderId,
    String? title,
    String? artists,
    String? language,
    String? type,
    String? series,
    String? groups,
    String? tags,
    String? publishedAt,
    String? bookmarkedAt,
    String? metadataSource,
    bool catalogMatched = false,
    bool overwriteMetadata = false,
    String? site,
    int? pageCount,
    DiscoveryContext? discoveryContext,
  }) => dbWriter.write((db) {
    final now = iso8601();
    var work = _workRow(db, galleryId);
    final wasNew = work == null;
    final lackedTags = (work?.tags ?? '').isEmpty;

    if (work != null) {
      final existing = work;
      if (overwriteMetadata || existing.metadataSource != 'manual') {
        if (title != null && title.isNotEmpty) existing.title = title;
        if (artists != null && artists.isNotEmpty) existing.artists = artists;
        if (language != null && language.isNotEmpty) existing.language = language;
        if (type != null && type.isNotEmpty) existing.type = type;
        if (series != null && series.isNotEmpty) existing.series = series;
        if (groups != null && groups.isNotEmpty) existing.groups = groups;
        if (tags != null && tags.isNotEmpty) existing.tags = tags;
        if (publishedAt != null && publishedAt.isNotEmpty) existing.publishedAt = publishedAt;
        if (metadataSource != null) existing.metadataSource = metadataSource;
        existing.catalogMatched = catalogMatched || existing.catalogMatched;
      }
      // The first site a work is known from stays its site.
      if (existing.site == null && site != null && site.isNotEmpty) existing.site = site;
      if (pageCount != null && pageCount > 0) existing.pageCount = pageCount;
      existing.updatedAt = now;
      updateWork(existing, db);
    } else {
      work = Work(
        galleryId: galleryId,
        title: title,
        artists: artists,
        language: language,
        type: type,
        series: series,
        groups: groups,
        tags: tags,
        bookmarkedAt: bookmarkedAt ?? now,
        publishedAt: publishedAt,
        updatedAt: now,
        metadataSource: metadataSource,
        catalogMatched: catalogMatched,
        site: site == null || site.isEmpty ? null : site,
        pageCount: pageCount != null && pageCount > 0 ? pageCount : null,
      );
      insertWork(work, db);
    }

    // A deleted last folder is recreated only when a new save actually needs one.
    var effectiveFolderId = folderId;
    if (effectiveFolderId == null && db.value<int>('SELECT COUNT(*) FROM folders') == 0) effectiveFolderId = unfiledFolder(db, defaults: preferences.defaults).id;
    if (effectiveFolderId != null) {
      final workId = work.id ?? db.value<int>('SELECT id FROM works WHERE gallery_id = ?', [galleryId]);
      if (workId != null) {
        db.execute(
          'INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?) ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)',
          [effectiveFolderId, workId, now],
        );
        // If assigned to a non-default folder, remove from default folder (미분류)
        final defaultId = db.value<int>("SELECT id FROM folders WHERE name = '미분류' ORDER BY sort_order ASC, id ASC LIMIT 1");
        if (defaultId != null && defaultId != effectiveFolderId) {
          db.execute('DELETE FROM folder_works WHERE folder_id = ? AND work_id = ?', [defaultId, workId]);
        }
      }
    }

    if (lackedTags && (wasNew || (work.tags ?? '').isNotEmpty) && work.id != null) applyFolderRules(work.id!, now, db);
    final item = comicItem(galleryId, work.tags);
    if (wasNew && discoveryContext != null) {
      TasteStore.record(TasteEventKind.save, item, db, context: discoveryContext);
    } else if (wasNew) {
      TasteStore.record(TasteEventKind.imported, item, db);
    } else {
      TasteStore.record(TasteEventKind.metadata, item, db);
    }
    return work;
  });

  void addWorkToFolder(int workId, int folderId) {
    final now = iso8601();
    dbWriter.write(
      (db) => db.execute(
        'INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?) ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)',
        [folderId, workId, now],
      ),
    );
  }

  void setManualTitle(int galleryId, String title) {
    final now = iso8601();
    dbWriter.write((db) => db.execute("UPDATE works SET title = ?, metadata_source = 'manual', updated_at = ? WHERE gallery_id = ?", [title, now, galleryId]));
  }

  void setNote(int galleryId, String note) {
    final now = iso8601();
    dbWriter.write((db) => db.execute('UPDATE works SET note = ?, updated_at = ? WHERE gallery_id = ?', [note, now, galleryId]));
  }

  void markOpened(int galleryId) {
    final now = iso8601();
    dbWriter.write((db) => db.execute('UPDATE works SET last_opened_at = ? WHERE gallery_id = ?', [now, galleryId]));
  }

  void moveWorkToFolder(int galleryId, int targetFolderId, {int? currentFolderId}) {
    final now = iso8601();
    dbWriter.write((db) {
      final workId = _workRow(db, galleryId)?.id;
      if (workId == null) return;
      if (currentFolderId != null) {
        db.execute('DELETE FROM folder_works WHERE folder_id = ? AND work_id = ?', [currentFolderId, workId]);
      } else {
        db.execute('DELETE FROM folder_works WHERE work_id = ?', [workId]);
      }
      db.execute(
        'INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?) ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)',
        [targetFolderId, workId, now],
      );
    });
  }

  /// A downloaded work deleted from other folders moves to Downloads; one deleted from Downloads
  /// takes its download with it.
  void deleteWork(int galleryId) {
    final deleted = dbWriter.write((db) {
      if (AppDatabaseDownloads.keepInDownloads(galleryId, db)) return false;
      TasteStore.record(TasteEventKind.remove, comicItem(galleryId), db);
      final workId = _workRow(db, galleryId)?.id;
      if (workId != null) {
        db.execute('DELETE FROM folder_works WHERE work_id = ?', [workId]);
        db.execute('DELETE FROM works WHERE id = ?', [workId]);
      }
      return true;
    });
    if (deleted) AppDatabaseDownloads.announceDeleted({galleryId});
  }

  /// Called after a cover changes, for caches and visual fingerprints added by later screens.
  void Function(int galleryId, String path)? onThumbnailReady;

  void setThumb(int galleryId, String status, {String? path, int? page}) {
    final now = iso8601();
    // Invalidate before observers receive the updated thumbnail record.
    if (path != null) LocalThumbnailCache.shared.invalidate(path);
    dbWriter.write((db) {
      if (status == 'failed' || status == 'gone') {
        db.execute('UPDATE works SET thumb_status = ?, thumb_failed_at = ? WHERE gallery_id = ?', [status, now, galleryId]);
      } else if (status == 'ready') {
        if (page != null) {
          db.execute('UPDATE works SET thumb_status = ?, thumb_path = ?, thumb_page = ?, thumb_failed_at = NULL WHERE gallery_id = ?', [
            status,
            path,
            page,
            galleryId,
          ]);
        } else {
          db.execute('UPDATE works SET thumb_status = ?, thumb_path = ?, thumb_failed_at = NULL WHERE gallery_id = ?', [status, path, galleryId]);
        }
      } else {
        db.execute('UPDATE works SET thumb_status = ?, thumb_path = NULL WHERE gallery_id = ?', [status, galleryId]);
      }
    });
    if (status == 'ready' && path != null) onThumbnailReady?.call(galleryId, path);
  }

  /// Keeps a saved work's page count once a website has said it; unsaved works are left alone.
  void fillPageCount(int galleryId, int? count) {
    if (count == null || count <= 0) return;
    dbWriter.write((db) => db.execute('UPDATE works SET page_count = ? WHERE gallery_id = ? AND COALESCE(page_count, 0) != ?', [count, galleryId, count]));
  }

  void setThumbPage(int galleryId, int page) => dbWriter.write((db) => db.execute('UPDATE works SET thumb_page = ? WHERE gallery_id = ?', [page, galleryId]));

  /// Ready is a local-file promise, not a property that survives moving an
  /// app container. Repair old absolute paths before choosing backfill work.
  void repairThumbnailReferences(Directory directory) {
    final records = dbWriter.read((db) => db.rows("SELECT gallery_id, thumb_path FROM works WHERE thumb_status = 'ready'"));
    final changes = <({int id, String? old, String? recovered})>[];
    for (final row in records) {
      final id = row['gallery_id'] as int, old = row['thumb_path'] as String?;
      if (old != null && AppStorage.isReadableThumbnail(File(old))) continue;
      final candidates = [File('${directory.path}/native_$id.jpg')];
      if (old != null && old.isNotEmpty) candidates.insert(0, File('${directory.path}/${old.split('/').last}'));
      changes.add((id: id, old: old, recovered: candidates.where(AppStorage.isReadableThumbnail).firstOrNull?.path));
    }
    if (changes.isEmpty) return;
    dbWriter.write((db) {
      for (final change in changes) {
        db.execute(
          "UPDATE works SET thumb_status = ?, thumb_path = ?, thumb_failed_at = NULL WHERE gallery_id = ? AND thumb_status = 'ready' AND COALESCE(thumb_path, '') = ?",
          [change.recovered == null ? 'missing' : 'ready', change.recovered, change.id, change.old ?? ''],
        );
      }
    });
    for (final change in changes) {
      if (change.old case final old?) LocalThumbnailCache.shared.invalidate(old);
      if (change.recovered case final recovered?) LocalThumbnailCache.shared.invalidate(recovered);
    }
  }

  /// Empty tags need filling until the site itself has answered: some works carry no tags
  /// there, and asking again would never fill them.
  static const _needsFill = '''
    (thumb_status != 'gone' AND (thumb_status IN ('missing', 'failed')
     OR (thumb_status = 'ready' AND COALESCE(thumb_path, '') = '')
     OR TRIM(COALESCE(title, '')) = ''
     OR (TRIM(COALESCE(tags, '')) = '' AND COALESCE(metadata_source, '') != 'manga')))
    ''';

  List<Work> worksNeedingFill({int limit = 8, Set<int> exclude = const {}}) => dbWriter.read((db) {
    final placeholders = exclude.isEmpty ? '' : 'AND gallery_id NOT IN (${exclude.join(',')})';
    return db.rows('SELECT * FROM works WHERE $_needsFill\n$placeholders\nORDER BY bookmarked_at DESC, id DESC\nLIMIT ?', [limit]).map(Work.fromRow).toList();
  });

  int countNeedingFill({Set<int> exclude = const {}}) {
    final exclusions = exclude.isEmpty ? '' : ' AND gallery_id NOT IN (${exclude.join(',')})';
    return dbWriter.read((db) => db.value<int>('SELECT COUNT(*) FROM works WHERE $_needsFill$exclusions') ?? 0);
  }

  // MARK: - Refresh queue

  /// Queues every saved work to be read from the site again. The queue lives in the
  /// database, so a refresh picks up where it stopped after the app closes, and a work
  /// that could not be fetched stays queued for the next run instead of being skipped.
  int queueRefresh() => dbWriter.write((db) {
    db.execute('DELETE FROM refresh_queue WHERE gallery_id NOT IN (SELECT gallery_id FROM works)');
    db.execute('INSERT OR IGNORE INTO refresh_queue (gallery_id) SELECT gallery_id FROM works');
    return db.value<int>('SELECT COUNT(*) FROM refresh_queue') ?? 0;
  });

  /// Queued works, newest saves first, like the fill queue.
  List<int> worksAwaitingRefresh({int limit = 8, Set<int> exclude = const {}}) => dbWriter.read((db) {
    final exclusions = exclude.isEmpty ? '' : 'WHERE w.gallery_id NOT IN (${exclude.join(',')})';
    return db.column<int>(
      'SELECT w.gallery_id FROM refresh_queue q JOIN works w ON w.gallery_id = q.gallery_id\n$exclusions\nORDER BY w.bookmarked_at DESC, w.id DESC\nLIMIT ?',
      [limit],
    );
  });

  int countAwaitingRefresh() => dbWriter.read((db) => db.value<int>('SELECT COUNT(*) FROM refresh_queue q JOIN works w ON w.gallery_id = q.gallery_id') ?? 0);

  /// Takes a work off the refresh queue once the site has answered for it.
  void finishRefresh(int galleryId) => dbWriter.write((db) => db.execute('DELETE FROM refresh_queue WHERE gallery_id = ?', [galleryId]));

  /// Works the queue still has to visit: missing information, or waiting for a refresh.
  int countPendingFill({Set<int> exclude = const {}}) {
    final exclusions = exclude.isEmpty ? '' : ' AND gallery_id NOT IN (${exclude.join(',')})';
    return dbWriter.read(
      (db) => db.value<int>('SELECT COUNT(*) FROM works WHERE ($_needsFill OR gallery_id IN (SELECT gallery_id FROM refresh_queue))$exclusions') ?? 0,
    );
  }

  List<int> savedGalleryIDs() => dbWriter.read((db) => db.column<int>('SELECT gallery_id FROM works ORDER BY bookmarked_at DESC, id DESC'));

  int worksCount() => dbWriter.read((db) => db.value<int>('SELECT COUNT(*) FROM works')!);

  int missingTitleCount() => dbWriter.read((db) => db.value<int>("SELECT COUNT(*) FROM works WHERE title IS NULL OR TRIM(title) = ''") ?? 0);

  // MARK: - Catalog Works

  CatalogWork? getCatalog(int galleryId) => dbWriter.read((db) {
    final row = db.row('SELECT * FROM catalog_works WHERE id = ?', [galleryId]);
    return row == null ? null : CatalogWork.fromRow(row);
  });

  int catalogCount() => dbWriter.read((db) => db.value<int>('SELECT COUNT(*) FROM catalog_works')!);

  List<int> listAllGalleryIds() => dbWriter.read((db) => db.column<int>('SELECT gallery_id FROM works ORDER BY id DESC'));

  List<int> listGalleryIdsNeedingMetadata() => dbWriter.read(
    (db) =>
        db.column<int>("SELECT gallery_id FROM works WHERE title IS NULL OR title = '' OR tags IS NULL OR tags = '' OR catalog_matched = 0 ORDER BY id DESC"),
  );

  static const _insertCatalog =
      'INSERT OR REPLACE INTO catalog_works (id, title, type, language, artists, groups, series, characters, tags, published) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)';

  static List<Object?> _catalogValues(CatalogWork item) => [
    item.id,
    item.title,
    item.type,
    item.language,
    item.artists,
    item.groups,
    item.series,
    item.characters,
    item.tags,
    item.published,
  ];

  int applyCatalogBatchToWorks(List<CatalogWork> items) {
    if (items.isEmpty) return 0;
    final now = iso8601();
    return dbWriter.write((db) {
      const updateSql = '''
        UPDATE works
        SET title = CASE WHEN (title IS NULL OR title = '' OR metadata_source != 'manual') THEN ? ELSE title END,
            artists = CASE WHEN (artists IS NULL OR artists = '' OR metadata_source != 'manual') THEN ? ELSE artists END,
            language = CASE WHEN (language IS NULL OR language = '' OR metadata_source != 'manual') THEN ? ELSE language END,
            type = CASE WHEN (type IS NULL OR type = '' OR metadata_source != 'manual') THEN ? ELSE type END,
            series = CASE WHEN (series IS NULL OR series = '' OR metadata_source != 'manual') THEN ? ELSE series END,
            groups = CASE WHEN (groups IS NULL OR groups = '' OR metadata_source != 'manual') THEN ? ELSE groups END,
            tags = CASE WHEN (tags IS NULL OR tags = '' OR metadata_source != 'manual') THEN ? ELSE tags END,
            published_at = CASE WHEN published_at IS NULL THEN ? ELSE published_at END,
            catalog_matched = 1,
            metadata_source = CASE WHEN metadata_source = 'manual' THEN 'manual' ELSE 'catalog' END,
            updated_at = ?
        WHERE gallery_id = ?
        ''';
      var updatedCount = 0;
      for (final item in items) {
        final untagged = db.value<int>("SELECT id FROM works WHERE gallery_id = ? AND COALESCE(tags, '') = ''", [item.id]);
        db.execute(updateSql, [item.title, item.artists, item.language, item.type, item.series, item.groups, item.tags, item.published, now, item.id]);
        if (db.changesCount > 0) updatedCount += 1;
        if (untagged != null && (item.tags ?? '').isNotEmpty) applyFolderRules(untagged, now, db);
        db.execute(_insertCatalog, _catalogValues(item));
      }
      return updatedCount;
    });
  }

  void upsertCatalogBatch(List<CatalogWork> batch) => dbWriter.write((db) {
    for (final item in batch) {
      db.execute(_insertCatalog, _catalogValues(item));
    }
  });

  void applyCatalogToWorks() {
    final now = iso8601();
    dbWriter.write((db) {
      final untagged = db.column<int>('''
        SELECT w.id FROM works w JOIN catalog_works c ON c.id = w.gallery_id
        WHERE COALESCE(w.tags, '') = '' AND COALESCE(c.tags, '') != ''
          AND (w.title IS NULL OR w.metadata_source != 'manual')
        ''');
      db.execute('''
        UPDATE works
        SET title = (SELECT c.title FROM catalog_works c WHERE c.id = works.gallery_id),
            artists = (SELECT c.artists FROM catalog_works c WHERE c.id = works.gallery_id),
            language = (SELECT c.language FROM catalog_works c WHERE c.id = works.gallery_id),
            type = (SELECT c.type FROM catalog_works c WHERE c.id = works.gallery_id),
            series = (SELECT c.series FROM catalog_works c WHERE c.id = works.gallery_id),
            groups = (SELECT c.groups FROM catalog_works c WHERE c.id = works.gallery_id),
            tags = (SELECT c.tags FROM catalog_works c WHERE c.id = works.gallery_id),
            published_at = (SELECT c.published FROM catalog_works c WHERE c.id = works.gallery_id),
            catalog_matched = 1,
            metadata_source = CASE WHEN metadata_source = 'manual' THEN 'manual' ELSE 'catalog' END
        WHERE EXISTS (SELECT 1 FROM catalog_works c WHERE c.id = works.gallery_id)
          AND (title IS NULL OR metadata_source != 'manual')
        ''');
      for (final id in untagged) {
        applyFolderRules(id, now, db);
      }
    });
  }

  // MARK: - Artists

  List<ArtistMemo> listArtists() => dbWriter.read((db) => db.rows('SELECT * FROM artists ORDER BY name ASC').map(ArtistMemo.fromRow).toList());

  ArtistMemo addFavoriteArtist(String name, {int kind = 0}) {
    final trimmedName = name.trim();
    return dbWriter.write((db) {
      final existing = db.row('SELECT * FROM artists WHERE name = ? AND kind = ?', [trimmedName, kind]);
      if (existing != null) return ArtistMemo.fromRow(existing);
      final artist = ArtistMemo(name: trimmedName, kind: kind);
      db.execute('INSERT INTO artists (name, kind, note, folder_id, bookmarked_at) VALUES (?, ?, ?, ?, ?)', [
        artist.name,
        artist.kind,
        artist.note,
        artist.folderId,
        artist.bookmarkedAt,
      ]);
      artist.id = db.lastInsertedRowID;
      return artist;
    });
  }

  void removeFavoriteArtist(String name, {int? kind}) {
    final trimmedName = name.trim();
    dbWriter.write((db) {
      if (kind != null) {
        db.execute('DELETE FROM artists WHERE name = ? AND kind = ?', [trimmedName, kind]);
      } else {
        db.execute('DELETE FROM artists WHERE name = ?', [trimmedName]);
      }
    });
  }

  void saveCollectionTag(String raw, SavedCollectionKind kind) {
    final name = kind.normalized(raw);
    if (name.isEmpty || kind == SavedCollectionKind.history) return;
    if (kind == SavedCollectionKind.search) {
      if (!savedSearches().contains(name)) toggleSavedSearch(name);
    } else if (kind.mangaKind case final code?) {
      final exists = listArtists().any((artist) => artist.kind == code && SavedCollectionKind.identity(artist.name) == SavedCollectionKind.identity(name));
      if (!exists) addFavoriteArtist(name, kind: code);
    }
  }

  bool toggleCollectionTag(String raw, SavedCollectionKind kind) {
    final name = kind.normalized(raw);
    if (name.isEmpty) return false;
    if (kind == SavedCollectionKind.search || kind == SavedCollectionKind.history) {
      final saved = savedSearches().contains(name);
      toggleSavedSearch(name);
      return !saved;
    }
    final code = kind.mangaKind;
    if (code == null) return false;
    final matching = listArtists()
        .where((artist) => artist.kind == code && SavedCollectionKind.identity(artist.name) == SavedCollectionKind.identity(name))
        .toList();
    if (matching.isEmpty) {
      saveCollectionTag(name, kind);
      return true;
    }
    for (final value in matching) {
      removeFavoriteArtist(value.name, kind: code);
    }
    return false;
  }

  // MARK: - Search library (SearchLibrary.swift)

  List<String> searchHistory() => dbWriter.read(
    (db) => db.column<String>('SELECT query FROM search_history WHERE used_at >= ? ORDER BY used_at DESC LIMIT 500', [
      SearchRetention.cutoff(preferences.defaults),
    ]),
  );

  List<String> savedSearches() => dbWriter.read((db) => db.column<String>('SELECT query FROM saved_searches ORDER BY query'));

  void recordSearch(String query) {
    final value = query.trim();
    if (value.isEmpty || PrivacySettings.isIncognito) return;
    dbWriter.write((db) {
      db.execute('INSERT OR REPLACE INTO search_history VALUES (?, ?)', [value, unixSeconds()]);
      db.execute('DELETE FROM search_history WHERE used_at < ?', [SearchRetention.cutoff(preferences.defaults)]);
    });
  }

  void deleteSearch(String query) => dbWriter.write((db) => db.execute('DELETE FROM search_history WHERE query = ?', [query]));
  void clearSearchHistory() => dbWriter.write((db) => db.execute('DELETE FROM search_history'));

  /// Saves each search not saved yet; returns how many were new.
  int addSavedSearches(List<String> queries) => dbWriter.write((db) {
    var added = 0;
    for (final query in queries) {
      final value = query.trim();
      if (value.isEmpty) continue;
      db.execute('INSERT OR IGNORE INTO saved_searches VALUES (?)', [value]);
      added += db.changesCount;
    }
    return added;
  });

  void toggleSavedSearch(String query) => dbWriter.write((db) {
    db.execute('DELETE FROM saved_searches WHERE query = ?', [query]);
    if (db.changesCount == 0) db.execute('INSERT INTO saved_searches VALUES (?)', [query]);
  });

  void reorderFolders(List<int> ids) {
    dbWriter.write((db) {
      final existing = db.column<int>('SELECT id FROM folders ORDER BY sort_order, id');
      final seen = <int>{};
      final completeOrder = [...ids, ...existing].where((id) => existing.contains(id) && seen.add(id)).toList();
      for (final (position, id) in completeOrder.indexed) {
        db.execute("UPDATE folders SET sort_order = ?, sync_id = COALESCE(sync_id, CASE WHEN name = '미분류' THEN 'unsorted' ELSE ? END) WHERE id = ?", [
          position,
          uuidString(),
          id,
        ]);
      }
      final order = db.column<String?>('SELECT sync_id FROM folders ORDER BY sort_order, id');
      db.execute("INSERT OR REPLACE INTO library_order VALUES ('folders', ?)", [encodeSwiftJson(order)]);
    });
    syncFoldersToAppGroup();
  }

  /// Downloaded works deleted from other folders move to Downloads; ones deleted from Downloads
  /// take their downloads with them.
  void deleteSelectedWorks(Set<int> ids) {
    final deleted = dbWriter.write((db) {
      final deleted = <int>{};
      for (final id in ids) {
        if (AppDatabaseDownloads.keepInDownloads(id, db)) continue;
        deleted.add(id);
        TasteStore.record(TasteEventKind.remove, comicItem(id), db);
        db.execute('DELETE FROM folder_works WHERE work_id IN (SELECT id FROM works WHERE gallery_id = ?)', [id]);
        db.execute('DELETE FROM works WHERE gallery_id = ?', [id]);
      }
      return deleted;
    });
    AppDatabaseDownloads.announceDeleted(deleted);
  }

  void moveSelectedWorks(Set<int> ids, int toFolderID, {int? from}) => dbWriter.write((db) {
    for (final id in ids) {
      final work = db.value<int>('SELECT id FROM works WHERE gallery_id = ?', [id]);
      if (work == null) continue;
      if (from != null) {
        db.execute('DELETE FROM folder_works WHERE work_id = ? AND folder_id = ?', [work, from]);
      } else {
        db.execute('DELETE FROM folder_works WHERE work_id = ?', [work]);
      }
      db.execute(
        'INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?) ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)',
        [toFolderID, work, iso8601()],
      );
    }
  });

  void pruneSearchHistory() {
    try {
      dbWriter.write((db) => db.execute('DELETE FROM search_history WHERE used_at < ?', [SearchRetention.cutoff(preferences.defaults)]));
    } on Object {
      // Pruning is best effort, as in the native app.
    }
  }

  // MARK: - SmartFolderLibrary

  @override
  List<SmartFolderChoice> folderChoices() => ruleFolderChoices();
  @override
  Set<String> defaultRuleSources() => ruleDefaultSources();
  @override
  FolderRule? rule(String forFolder) => ruleForFolder(forFolder);
  @override
  List<FolderRule> smartRules() => folderRules().map((entry) => entry.rule).toList();
  @override
  int matchingCount(FolderRule rule) => matchingWorkCount(rule);
  @override
  int matchingCountElsewhere(FolderRule rule) => matchingWorkCountElsewhere(rule);
  @override
  String createRuleFolder(String named) => createRuleFolderNamed(named);
  @override
  void saveRule(FolderRule rule) => saveFolderRule(rule);
  @override
  void deleteRule(String forFolder) => deleteFolderRule(forFolder);
  @override
  void fill(FolderRule rule) => fillRule(rule);
}

abstract final class SearchRetention {
  static int days(Preferences defaults) => defaults.integerOrNull('search.retentionDays') ?? 0;

  static double cutoff(Preferences defaults) {
    final days = SearchRetention.days(defaults);
    return days == 0 ? 0 : unixSeconds(DateTime.now().subtract(Duration(seconds: days * 86400)));
  }
}
