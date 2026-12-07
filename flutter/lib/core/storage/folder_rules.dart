import 'dart:convert';
import 'dart:typed_data';

import '../../domain/models.dart';
import '../booru/booru_models.dart';
import '../booru/booru_store.dart';
import '../content/gallery_content.dart';
import '../support/preferences.dart';
import '../support/sql_database.dart';
import '../support/swift_json.dart';
import '../taste/taste_models.dart';
import '../taste/taste_store.dart';
import 'app_database.dart';
import 'folder_palette.dart';
import 'work_query.dart';

/// A smart folder's rule. A folder has at most one, kept in its own row so sync merges
/// edits folder by folder, and folders are named by their sync identity.
class FolderRule {
  FolderRule({required this.folder, required this.query, this.excluded = '', this.isEnabled, this.sources, this.includesOtherFolders, this.keepsOriginal, this.matchesAnyTag});

  static const keyPrefix = 'folder_rule.';
  String folder;
  String query;
  String excluded;

  /// Switching a rule off keeps its tags. Optional so rules saved before this still decode.
  bool? isEnabled;

  /// Folders the rule reads from. Absent follows wherever new saves land.
  List<String>? sources;

  /// Reads every folder, including ones made later.
  bool? includesOtherFolders;

  /// Comics only: a matching work also stays in the folder it came from. Rules saved before
  /// this choice existed copied, so absent reads as true; the editor always writes it.
  /// Images are in one folder at a time and always move.
  bool? keepsOriginal;

  /// A work or image needs one of the tags instead of every one. Absent, as in rules saved
  /// before this choice, means every tag.
  bool? matchesAnyTag;

  String get id => folder;
  bool get matchesAny => matchesAnyTag == true;
  bool get isActive => isEnabled != false;
  bool get copies => keepsOriginal ?? true;
  WorkQuery get workQuery => WorkQuery(query, excluding: excluded, matchingAny: matchesAny);

  /// The mark stays with the name, so every list of folders shows it.
  static String markedName(String name, {required bool isSmart}) => isSmart ? '$name ✦' : name;

  /// Parsed once, because a library is scanned on every edit of the tags.
  bool Function(BooruPost post) get postMatcher {
    if (workQuery.isEmpty) return (_) => false;
    bool separator(String character) => isWhitespace(character) || character == ',';
    final terms = swiftSplit(query, separator);
    // One line needs every term; a line each needs any one. A `-` term always keeps an image out.
    final wanted = matchesAny ? terms.where((term) => !term.startsWith('-')).toList() : terms;
    final required = BooruBlacklist(wanted.join(matchesAny ? '\n' : ' '));
    final leftOut = [
      ...swiftSplit(excluded, separator),
      if (matchesAny) ...terms.where((term) => term.startsWith('-')).map((term) => term.substring(1)),
    ];
    final refused = BooruBlacklist(leftOut.join('\n'));
    return (post) => required.contains(post) && !refused.contains(post);
  }

  factory FolderRule.fromJson(JsonObject json) => FolderRule(
    folder: json.string('folder'),
    query: json.string('query'),
    excluded: json.string('excluded'),
    isEnabled: json.booleanOrNull('isEnabled'),
    sources: json.stringsOrNull('sources'),
    includesOtherFolders: json.booleanOrNull('includesOtherFolders'),
    keepsOriginal: json.booleanOrNull('keepsOriginal'),
    matchesAnyTag: json.booleanOrNull('matchesAnyTag'),
  );

  JsonObject toJson() => <String, Object?>{'folder': folder, 'query': query, 'excluded': excluded}
    ..putIfPresent('isEnabled', isEnabled)
    ..putIfPresent('sources', sources)
    ..putIfPresent('includesOtherFolders', includesOtherFolders)
    ..putIfPresent('keepsOriginal', keepsOriginal)
    ..putIfPresent('matchesAnyTag', matchesAnyTag);

  /// A row that cannot be read, say from a newer version, is skipped.
  static FolderRule? tryDecode(List<int> data) {
    try {
      return FolderRule.fromJson(decodeJsonObject(data));
    } on Object {
      return null;
    }
  }

  @override
  bool operator ==(Object other) => other is FolderRule && encodeJsonString(toJson()) == encodeJsonString(other.toJson());

  @override
  int get hashCode => encodeJsonString(toJson()).hashCode;
}

class SmartFolderChoice {
  const SmartFolderChoice({required this.id, required this.name, required this.canBeSmart});
  final String id;
  final String name;
  final bool canBeSmart;

  @override
  bool operator ==(Object other) => other is SmartFolderChoice && other.id == id && other.name == name && other.canBeSmart == canBeSmart;
  @override
  int get hashCode => Object.hash(id, name, canBeSmart);
}

/// What a smart folder needs from either library.
abstract interface class SmartFolderLibrary {
  List<SmartFolderChoice> folderChoices();

  /// Where new saves land, which is what a rule reads unless it says otherwise.
  Set<String> defaultRuleSources();
  FolderRule? rule(String forFolder);
  List<FolderRule> smartRules();
  int matchingCount(FolderRule rule);

  /// Saved works that match the tags but sit in folders the rule does not look in.
  int matchingCountElsewhere(FolderRule rule);
  String createRuleFolder(String named);
  void saveRule(FolderRule rule);
  void deleteRule(String forFolder);
  void fill(FolderRule rule);
}

abstract final class LibrarySavePreferences {
  static const defaultFolderKey = 'library.defaultFolderIdentity';
  static const legacyDefaultFolderKey = 'library.defaultFolder';
  static const rulesEnabledKey = 'library.folderRules';
  static bool rulesEnabled(Preferences defaults) => defaults.boolean(rulesEnabledKey) ?? true;

  /// Row IDs differ between devices, so an older local choice moves to the folder's identity.
  static String? defaultFolderIdentity(SqlDatabase db, Preferences defaults) {
    final identity = defaults.string(defaultFolderKey);
    if (identity != null) return identity;
    final legacy = defaults.integer(legacyDefaultFolderKey);
    if (legacy == 0) return null;
    final found = db.value<String>('SELECT sync_id FROM folders WHERE id = ?', [legacy]);
    if (found == null) return null;
    defaults.set(defaultFolderKey, found);
    defaults.remove(legacyDefaultFolderKey);
    return found;
  }
}

extension AppDatabaseFolderRules on AppDatabase {
  static const _legacyRulesKey = 'folder_rules';

  /// A row that cannot be read, say from a newer version, never blocks a save.
  static List<FolderRule> fetchFolderRules(SqlDatabase db) =>
      db.column<Uint8List>('SELECT value FROM library_order WHERE key GLOB ?', ['${FolderRule.keyPrefix}*']).map(FolderRule.tryDecode).nonNulls.toList();

  static void storeFolderRule(FolderRule rule, SqlDatabase db) =>
      db.execute('INSERT OR REPLACE INTO library_order VALUES (?, ?)', [FolderRule.keyPrefix + rule.folder, encodeSwiftJson(rule.toJson())]);

  /// Rules used to share one synced row. The first rule of each folder is the one kept.
  static void adoptLegacyFolderRules(SqlDatabase db) {
    final data = db.value<Uint8List>('SELECT value FROM library_order WHERE key = ?', [_legacyRulesKey]);
    if (data == null) return;
    final filled = fetchFolderRules(db).map((rule) => rule.folder).toSet();
    List<FolderRule> legacy;
    try {
      legacy = (jsonDecode(utf8.decode(data)) as List).map((value) => FolderRule.fromJson(jsonObject(value))).toList();
    } on Object {
      legacy = [];
    }
    for (final rule in legacy) {
      if (filled.add(rule.folder)) storeFolderRule(rule, db);
    }
    db.execute('DELETE FROM library_order WHERE key = ?', [_legacyRulesKey]);
  }

  void adoptLegacyRules() => dbWriter.write(adoptLegacyFolderRules);

  /// Rules whose folder was deleted, here or on another device, are skipped.
  static int? folderIDOfRule(FolderRule rule, SqlDatabase db) => db.value<int>('SELECT id FROM folders WHERE sync_id = ?', [rule.folder]);

  static String folderIdentity(int id, SqlDatabase db) {
    final identity = db.value<String>('SELECT sync_id FROM folders WHERE id = ?', [id]);
    if (identity != null) return identity;
    final name = db.value<String>('SELECT name FROM folders WHERE id = ?', [id]);
    final created = name == '미분류' ? 'unsorted' : uuidString();
    db.execute('UPDATE folders SET sync_id = ? WHERE id = ?', [created, id]);
    return created;
  }

  String identityOfFolder(int id) => dbWriter.write((db) => folderIdentity(id, db));

  int? folderIDForIdentity(String identity) => dbWriter.read((db) => db.value<int>('SELECT id FROM folders WHERE sync_id = ?', [identity]));

  /// The saved works in a folder, by number.
  List<int> galleryIDsInFolder(int folderID) =>
      dbWriter.read((db) => db.column<int>('SELECT w.gallery_id FROM folder_works fw JOIN works w ON w.id = fw.work_id WHERE fw.folder_id = ?', [folderID]));

  /// Every saved work by number, with the folders holding it.
  Map<int, Set<int>> savedWorkFolders() => dbWriter.read((db) {
    final folders = <int, Set<int>>{};
    for (final row in db.rows('SELECT w.gallery_id AS gallery_id, fw.folder_id AS folder_id FROM works w LEFT JOIN folder_works fw ON fw.work_id = w.id')) {
      final ids = folders.putIfAbsent(row['gallery_id'] as int, () => <int>{});
      final folder = row['folder_id'];
      if (folder is int) ids.add(folder);
    }
    return folders;
  });

  /// Takes a work out of folders, into Unfiled when no folder is left.
  void removeWorkFromFolders(int galleryId, Set<int> folderIDs) {
    if (folderIDs.isEmpty) return;
    final left = dbWriter.write((db) {
      final workID = db.value<int>('SELECT id FROM works WHERE gallery_id = ?', [galleryId]);
      if (workID == null) return -1;
      db.execute('DELETE FROM folder_works WHERE work_id = ? AND folder_id IN (${folderIDs.join(',')})', [workID]);
      return db.value<int>('SELECT COUNT(*) FROM folder_works WHERE work_id = ?', [workID]) ?? 0;
    });
    if (left == 0) addWork(galleryId, unfiledFolderID());
  }

  /// Unfiled, where a work in no other folder belongs.
  int unfiledFolderID() {
    final unfiled = listFolders().where((folder) => folder.name == '미분류').firstOrNull?.id;
    if (unfiled != null) return unfiled;
    final id = ensureDefaultFolder().id;
    if (id == null) throw StateError('No Unfiled folder');
    return id;
  }

  /// Takes a work out of a folder. A work no other folder holds leaves the library, as removing
  /// its bookmark would.
  void removeWorkFromFolder(int galleryId, int folderID) {
    final others = dbWriter.write((db) {
      final workID = db.value<int>('SELECT id FROM works WHERE gallery_id = ?', [galleryId]);
      if (workID == null) return -1;
      db.execute('DELETE FROM folder_works WHERE folder_id = ? AND work_id = ?', [folderID, workID]);
      return db.value<int>('SELECT COUNT(*) FROM folder_works WHERE work_id = ?', [workID]) ?? 0;
    });
    if (others == 0) deleteWork(galleryId);
  }

  List<({FolderRule rule, Folder folder})> folderRules() => dbWriter.read((db) {
    final folders = AppDatabase.fetchFolders(db);
    final rules = <({FolderRule rule, Folder folder})>[];
    for (final rule in fetchFolderRules(db)) {
      final id = folderIDOfRule(rule, db);
      final folder = folders.where((folder) => folder.id == id).firstOrNull;
      if (id != null && folder != null) rules.add((rule: rule, folder: folder));
    }
    rules.sort((a, b) {
      final order = a.folder.sortOrder.compareTo(b.folder.sortOrder);
      return order != 0 ? order : (a.folder.id ?? 0).compareTo(b.folder.id ?? 0);
    });
    return rules;
  });

  /// Unfiled and the default save folder: a work anywhere else was put there by someone.
  List<int> _landingFolderIDs(SqlDatabase db) {
    final ids = db.column<int>("SELECT id FROM folders WHERE name = '미분류'");
    final identity = LibrarySavePreferences.defaultFolderIdentity(db, preferences.defaults);
    final id = identity == null ? null : db.value<int>('SELECT id FROM folders WHERE sync_id = ?', [identity]);
    if (id != null) ids.add(id);
    return ids;
  }

  /// Which works a rule may take, over `works` aliased as `w`.
  String? _sourceCondition(FolderRule rule, SqlDatabase db) {
    if (rule.includesOtherFolders == true) return null;
    String list(List<int> ids) => ids.join(',');
    if (rule.sources == null) {
      return 'NOT EXISTS (SELECT 1 FROM folder_works fw WHERE fw.work_id = w.id AND fw.folder_id NOT IN (${list(_landingFolderIDs(db))}))';
    }
    return 'EXISTS (SELECT 1 FROM folder_works fw WHERE fw.work_id = w.id AND fw.folder_id IN (${list(_sourceFolderIDs(rule, db))}))';
  }

  /// The folders a rule looks in, never its own: where a moving rule takes works from.
  List<int> _sourceFolderIDs(FolderRule rule, SqlDatabase db) {
    final own = folderIDOfRule(rule, db);
    final List<int> ids;
    final sources = rule.sources;
    if (rule.includesOtherFolders == true) {
      ids = db.column<int>('SELECT id FROM folders');
    } else if (sources != null) {
      ids = sources.isEmpty ? [] : db.column<int>('SELECT id FROM folders WHERE sync_id IN (${List.filled(sources.length, '?').join(',')})', sources);
    } else {
      ids = _landingFolderIDs(db);
    }
    return ids.where((id) => id != own).toList();
  }

  (String, List<Object?>) _matching(FolderRule rule, SqlDatabase db) {
    final (conditions, arguments) = rule.workQuery.conditions;
    final source = _sourceCondition(rule, db);
    return (source == null ? conditions : '$conditions AND $source', arguments);
  }

  int matchingWorkCount(FolderRule rule) {
    if (rule.workQuery.isEmpty) return 0;
    return dbWriter.read((db) {
      final (conditions, arguments) = _matching(rule, db);
      return db.value<int>('SELECT COUNT(*) FROM works w WHERE $conditions', arguments) ?? 0;
    });
  }

  int matchingWorkCountElsewhere(FolderRule rule) {
    if (rule.workQuery.isEmpty || rule.includesOtherFolders == true) return 0;
    return dbWriter.read((db) {
      final (conditions, arguments) = rule.workQuery.conditions;
      final source = _sourceCondition(rule, db);
      if (source == null) return 0;
      final own = folderIDOfRule(rule, db) ?? -1;
      return db.value<int>(
            'SELECT COUNT(*) FROM works w WHERE $conditions AND NOT ($source) AND NOT EXISTS (SELECT 1 FROM folder_works fw WHERE fw.work_id = w.id AND fw.folder_id = ?)',
            [...arguments, own],
          ) ??
          0;
    });
  }

  /// Files saved works in a folder. A copying rule leaves them where they were too; a moving
  /// rule takes them out of the folders it looked in. Either way they leave Unfiled, which holds
  /// only works in no other folder.
  void addMatchingWorks(FolderRule rule, int toFolder) {
    if (rule.workQuery.isEmpty) return;
    final now = iso8601();
    dbWriter.write((db) {
      final (conditions, arguments) = _matching(rule, db);
      final matched = db.column<int>('SELECT w.id FROM works w WHERE $conditions', arguments);
      for (final workID in matched) {
        // Filing by a rule is not a new save, so a work already there keeps its date.
        db.execute('INSERT OR IGNORE INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?)', [toFolder, workID, now]);
      }
      if (!rule.copies) {
        final sources = _sourceFolderIDs(rule, db).where((id) => id != toFolder).toList();
        if (sources.isNotEmpty) {
          for (final workID in matched) {
            db.execute('DELETE FROM folder_works WHERE work_id = ? AND folder_id IN (${sources.join(',')})', [workID]);
          }
        }
      }
      _leaveUnfiledWhenIn(toFolder, db);
    });
  }

  static void _leaveUnfiledWhenIn(int folderID, SqlDatabase db) {
    final unfiled = db.value<int>("SELECT id FROM folders WHERE name = '미분류' ORDER BY sort_order ASC, id ASC LIMIT 1");
    if (unfiled == null || unfiled == folderID) return;
    db.execute('DELETE FROM folder_works WHERE folder_id = ? AND work_id IN (SELECT work_id FROM folder_works WHERE folder_id = ?)', [unfiled, folderID]);
  }

  /// Runs once for a new save and once when its tags first arrive, so a work a person
  /// moves stays where they put it, whether or not it fits the folder's tags.
  /// Every copying rule that matches adds the work; the first moving rule in folder order
  /// takes it out of where it was, and later moving rules leave it alone.
  void applyFolderRules(int toWork, String now, SqlDatabase db) {
    if (!LibrarySavePreferences.rulesEnabled(preferences.defaults)) return;
    final order = db.column<String>('SELECT sync_id FROM folders WHERE sync_id IS NOT NULL ORDER BY sort_order, id');
    int position(FolderRule rule) {
      final index = order.indexOf(rule.folder);
      return index < 0 ? order.length : index;
    }

    // Read once, or the first match would hide the work from every later rule.
    final rules = fetchFolderRules(db).where((rule) {
      if (!rule.isActive || rule.workQuery.isEmpty) return false;
      final source = _sourceCondition(rule, db);
      if (source == null) return true;
      return db.exists('SELECT EXISTS(SELECT 1 FROM works w WHERE w.id = ? AND $source)', [toWork]);
    }).toList()..sort((a, b) => position(a).compareTo(position(b)));
    final before = db.column<int>('SELECT folder_id FROM folder_works WHERE work_id = ?', [toWork]).toSet();
    var moved = false;
    for (final rule in rules) {
      if (!rule.copies && moved) continue;
      final folderID = folderIDOfRule(rule, db);
      if (folderID == null) continue;
      final (conditions, arguments) = rule.workQuery.conditions;
      if (!db.exists('SELECT EXISTS(SELECT 1 FROM works w WHERE w.id = ? AND $conditions)', [toWork, ...arguments])) continue;
      db.execute('INSERT OR IGNORE INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?)', [folderID, toWork, now]);
      if (!rule.copies) {
        moved = true;
        // Only folders it was in before, so a copy another smart folder just made stays.
        for (final source in _sourceFolderIDs(rule, db)) {
          if (source != folderID && before.contains(source)) db.execute('DELETE FROM folder_works WHERE folder_id = ? AND work_id = ?', [source, toWork]);
        }
      }
      final unfiled = db.value<int>("SELECT id FROM folders WHERE name = '미분류' ORDER BY sort_order ASC, id ASC LIMIT 1");
      if (unfiled == null || unfiled == folderID) continue;
      db.execute('DELETE FROM folder_works WHERE folder_id = ? AND work_id = ?', [unfiled, toWork]);
    }
  }

  List<int> folderIDs(int galleryId) => dbWriter.read(
    (db) =>
        db.column<int>('SELECT fw.folder_id FROM folder_works fw JOIN works w ON w.id = fw.work_id WHERE w.gallery_id = ? ORDER BY fw.added_at', [galleryId]),
  );

  /// Holds and quick saves land here; a folder deleted since falls back to Unfiled. [listed] reuses a
  /// folder list already read, which is slow to read again in a library with many folders.
  Folder defaultSaveFolder({List<Folder>? listed}) {
    final folders = listed ?? listFolders();
    final chosen = dbWriter.read((db) {
      final identity = LibrarySavePreferences.defaultFolderIdentity(db, preferences.defaults);
      return identity == null ? null : db.value<int>('SELECT id FROM folders WHERE sync_id = ?', [identity]);
    });
    return folders.where((folder) => folder.id == chosen).firstOrNull ??
        folders.where((folder) => folder.name == '미분류').firstOrNull ??
        folders.firstOrNull ??
        ensureDefaultFolder();
  }

  /// Adding a work to a real folder takes it out of Unfiled.
  void addWork(int galleryId, int folderID) {
    final now = iso8601();
    dbWriter.write((db) {
      final workID = db.value<int>('SELECT id FROM works WHERE gallery_id = ?', [galleryId]);
      if (workID == null) return;
      db.execute(
        'INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?) ON CONFLICT(folder_id, work_id) DO UPDATE SET added_at = MAX(added_at, excluded.added_at)',
        [folderID, workID, now],
      );
      _leaveUnfiledWhenIn(folderID, db);
    });
  }

  /// For merges, which can bring a work's Unfiled membership along with real folders.
  static void leaveUnfiled(int workID, SqlDatabase db) => db.execute(
    '''
    DELETE FROM folder_works
    WHERE work_id = ? AND folder_id IN (SELECT id FROM folders WHERE name = '미분류')
      AND EXISTS (SELECT 1 FROM folder_works fw JOIN folders f ON f.id = fw.folder_id WHERE fw.work_id = ? AND f.name != '미분류')
    ''',
    [workID, workID],
  );

  // SmartFolderLibrary

  List<SmartFolderChoice> ruleFolderChoices() => dbWriter.write(
    (db) => [
      for (final folder in AppDatabase.fetchFolders(db))
        if (folder.id != null) SmartFolderChoice(id: folderIdentity(folder.id!, db), name: folder.displayName, canBeSmart: true),
    ],
  );

  Set<String> ruleDefaultSources() => dbWriter.write((db) => {for (final id in _landingFolderIDs(db)) folderIdentity(id, db)});

  FolderRule? ruleForFolder(String id) => dbWriter.read((db) => fetchFolderRules(db).where((rule) => rule.folder == id).firstOrNull);

  String createRuleFolderNamed(String name) {
    final id = createFolder(name: name).id;
    if (id == null) throw const BooruError(BooruErrorKind.storage);
    return identityOfFolder(id);
  }

  void saveFolderRule(FolderRule rule) => dbWriter.write((db) => storeFolderRule(rule, db));

  void deleteFolderRule(String id) => dbWriter.write((db) => db.execute('DELETE FROM library_order WHERE key = ?', [FolderRule.keyPrefix + id]));

  void fillRule(FolderRule rule) {
    final id = dbWriter.read((db) => folderIDOfRule(rule, db));
    if (id != null) addMatchingWorks(rule, id);
  }
}

extension BooruStoreFolderRules on BooruStore {
  static List<FolderRule> fetchFolderRules(SqlDatabase db) => db
      .column<String>('SELECT value FROM settings WHERE key GLOB ?', ['${FolderRule.keyPrefix}*'])
      .map((value) => FolderRule.tryDecode(utf8.encode(value)))
      .nonNulls
      .toList();

  static void storeFolderRule(FolderRule rule, SqlDatabase db) =>
      db.execute('INSERT OR REPLACE INTO settings VALUES (?, ?)', [FolderRule.keyPrefix + rule.folder, encodeSwiftJsonString(rule.toJson())]);

  /// New favorites land in each server's save folder: its Uncategorized unless another is chosen.
  static Set<String> landingFolders(SqlDatabase db) => {
    ...db.column<String>("SELECT id FROM folders WHERE id GLOB ? OR id = 'unsorted'", ['${BooruFolder.uncategorizedPrefix}*']),
    for (final server in BooruStore.decodedServers(db)) ?server.saveFolder,
  };

  static bool _reads(FolderRule rule, String folder, Set<String> landing) {
    // Images kept only for their downloads are not favorites a rule files.
    if (folder == rule.folder || folder == BooruFolder.downloadsID) return false;
    if (rule.includesOtherFolders == true) return true;
    return rule.sources?.contains(folder) ?? landing.contains(folder);
  }

  /// An image is in one folder, so the first matching smart folder takes it: one of its server's
  /// own or a global one. Only new favorites come through here, so an image a person moves stays
  /// where they put it.
  static String smartDestination(BooruPost post, String landing, SqlDatabase db, Preferences defaults) {
    if (!LibrarySavePreferences.rulesEnabled(defaults)) return landing;
    final landingFolders = BooruStoreFolderRules.landingFolders(db);
    final rules = fetchFolderRules(db).where((rule) => rule.isActive && _reads(rule, landing, landingFolders)).toList();
    if (rules.isEmpty) return landing;
    for (final row in db.rows('SELECT id, server_id FROM folders ORDER BY position, name')) {
      final owner = row['server_id'] as String?;
      if (owner != null && owner != post.serverID) continue;
      final match = rules.where((rule) => rule.folder == row['id']).firstOrNull;
      if (match != null && match.postMatcher(post)) return row['id'] as String;
    }
    return landing;
  }

  /// Saved images the rule's folder would take: those it reads, of a server the folder may hold.
  List<BooruPost> _matches(FolderRule rule) {
    final matcher = rule.postMatcher, landing = database.read(landingFolders), target = folder(rule.folder);
    return [
      for (final record in favoriteRecords())
        if (_reads(rule, record.folderID, landing) && (target?.holds(record.post.serverID) ?? true) && matcher(record.post)) record.post,
    ];
  }

  List<SmartFolderChoice> ruleFolderChoices() => [
    for (final folder in folders()) SmartFolderChoice(id: folder.id, name: labeledName(folder), canBeSmart: true),
  ];

  Set<String> ruleDefaultSources() {
    final landing = database.read(landingFolders);
    return folders().map((folder) => folder.id).where(landing.contains).toSet();
  }

  FolderRule? ruleForFolder(String id) => database.read((db) => fetchFolderRules(db).where((rule) => rule.folder == id).firstOrNull);

  List<FolderRule> ruleList() {
    final rules = database.read(fetchFolderRules);
    return [for (final folder in folders()) ?rules.where((rule) => rule.folder == folder.id).firstOrNull];
  }

  int matchingRuleCount(FolderRule rule) => _matches(rule).length;

  int matchingRuleCountElsewhere(FolderRule rule) {
    final matcher = rule.postMatcher, landing = database.read(landingFolders), target = folder(rule.folder);
    return favoriteRecords()
        .where(
          (record) =>
              record.folderID != rule.folder &&
              !_reads(rule, record.folderID, landing) &&
              (target?.holds(record.post.serverID) ?? true) &&
              matcher(record.post),
        )
        .length;
  }

  void saveFolderRule(FolderRule rule) => setSetting(FolderRule.keyPrefix + rule.folder, encodeSwiftJsonString(rule.toJson()));

  void deleteFolderRule(String id) => removeSetting(FolderRule.keyPrefix + id);

  void fillRule(FolderRule rule) => moveFavorites(_matches(rule), rule.folder);
}

/// Image folders as one server sees them, for a smart folder of that server: its own folders and
/// the global ones, and a new folder made in it. Without a server, it is every folder and a new
/// folder is global.
class BooruServerFolders implements SmartFolderLibrary {
  BooruServerFolders(this.store, this.serverID);
  final BooruStore store;
  final String? serverID;

  bool _shown(String id) => serverID == null || (store.folder(id)?.holds(serverID!) ?? false);

  @override
  List<SmartFolderChoice> folderChoices() => serverID == null
      ? store.folderChoices()
      : [for (final folder in store.foldersForServer(serverID!)) SmartFolderChoice(id: folder.id, name: folder.displayName, canBeSmart: true)];

  @override
  Set<String> defaultRuleSources() => store.defaultRuleSources().where(_shown).toSet();

  @override
  FolderRule? rule(String forFolder) => store.rule(forFolder);

  @override
  List<FolderRule> smartRules() => store.smartRules().where((rule) => _shown(rule.folder)).toList();

  @override
  int matchingCount(FolderRule rule) => store.matchingCount(rule);

  @override
  int matchingCountElsewhere(FolderRule rule) => store.matchingCountElsewhere(rule);

  @override
  String createRuleFolder(String named) => store.saveFolder(name: named, serverID: store.newFolderServer(serverID));

  @override
  void saveRule(FolderRule rule) => store.saveRule(rule);

  @override
  void deleteRule(String forFolder) => store.deleteRule(forFolder);

  @override
  void fill(FolderRule rule) => store.fill(rule);
}

/// Comics works whose download is complete on this device, by number. The app's DownloadStore
/// answers; the database asks when a work leaves the library.
abstract final class DownloadedWorks {
  static bool Function(int galleryId) contains = _none;

  /// Works deleted from the Downloads folder, whose downloads go with them.
  static void Function(Set<int> galleryIds)? deleted;

  static bool _none(int galleryId) => false;
}

/// Downloads: where a downloaded work that is saved nowhere else is kept, so Saved shows it.
/// Putting it in another folder takes it out of Downloads (a trigger does this however it gets
/// there); deleting it from another folder brings it back here; deleting it here deletes the
/// download too. Its stored name is a sentinel, shown in the app's language, like Unfiled's.
extension AppDatabaseDownloads on AppDatabase {
  static const identity = 'downloads';
  static const name = '다운로드';

  /// Takes a work out of Downloads as soon as it is in any other folder.
  static void installTrigger(SqlDatabase db) => db.execute('''
    CREATE TRIGGER IF NOT EXISTS folder_works_leave_downloads AFTER INSERT ON folder_works
    WHEN NEW.folder_id NOT IN (SELECT id FROM folders WHERE sync_id = 'downloads')
    BEGIN
      DELETE FROM folder_works WHERE work_id = NEW.work_id AND folder_id IN (SELECT id FROM folders WHERE sync_id = 'downloads');
    END
    ''');

  static int? folderIDIn(SqlDatabase db, {required bool creating}) {
    final existing = db.value<int>('SELECT id FROM folders WHERE sync_id = ? LIMIT 1', [identity]);
    if (existing != null || !creating) return existing;
    final order = (db.value<int>('SELECT MAX(sort_order) FROM folders') ?? 0) + 1;
    // Names are unique: a folder someone already named so keeps its name.
    var folderName = name, number = 1;
    while (db.exists('SELECT EXISTS(SELECT 1 FROM folders WHERE name = ?)', [folderName])) {
      number += 1;
      folderName = '$name $number';
    }
    db.execute('INSERT INTO folders (name, color, sort_order, created_at, sync_id) VALUES (?, ?, ?, ?, ?)', [
      folderName,
      FolderPalette.gray,
      order,
      iso8601(),
      identity,
    ]);
    return db.lastInsertedRowID;
  }

  int? downloadsFolderID() => dbWriter.read((db) => folderIDIn(db, creating: false));

  /// Whether a saved work is in Downloads and no other folder: kept for its download, not bookmarked.
  bool isOnlyInDownloads(int galleryId) => dbWriter.read((db) => onlyInDownloads(galleryId, db));

  static bool onlyInDownloads(int galleryId, SqlDatabase db) {
    final folders = db.column<String?>(
      'SELECT f.sync_id FROM folder_works fw JOIN works w ON w.id = fw.work_id JOIN folders f ON f.id = fw.folder_id WHERE w.gallery_id = ?',
      [galleryId],
    );
    return folders.length == 1 && folders.single == identity;
  }

  /// A downloaded work deleted from another folder goes to Downloads instead of leaving the
  /// library. True when it was moved; false when it should be deleted.
  static bool keepInDownloads(int galleryId, SqlDatabase db) {
    if (!DownloadedWorks.contains(galleryId) || onlyInDownloads(galleryId, db)) return false;
    final workID = db.value<int>('SELECT id FROM works WHERE gallery_id = ?', [galleryId]);
    if (workID == null) return false;
    final folder = folderIDIn(db, creating: true);
    if (folder == null) return false;
    db.execute('DELETE FROM folder_works WHERE work_id = ?', [workID]);
    db.execute('INSERT INTO folder_works (folder_id, work_id, added_at) VALUES (?, ?, ?)', [folder, workID, iso8601()]);
    return true;
  }

  /// Tells the downloads that these deleted works' files go too.
  static void announceDeleted(Set<int> ids) {
    final downloaded = {for (final id in ids) if (DownloadedWorks.contains(id)) id};
    if (downloaded.isNotEmpty) DownloadedWorks.deleted?.call(downloaded);
  }

  /// A finished download saved nowhere is saved to Downloads. Returns whether it was added.
  bool saveToDownloads(NativeGallery gallery, {String? site}) {
    if (dbWriter.read((db) => db.exists('SELECT EXISTS(SELECT 1 FROM works WHERE gallery_id = ?)', [gallery.id]))) return false;
    final folder = dbWriter.write((db) => folderIDIn(db, creating: true));
    upsertWork(
      galleryId: gallery.id,
      folderId: folder,
      title: gallery.title,
      artists: gallery.artists.join(', '),
      language: gallery.language,
      type: gallery.type,
      tags: gallery.tags.join(', '),
      metadataSource: 'remote',
      site: site,
      pageCount: gallery.displayedPageCount,
    );
    return true;
  }

  /// A download deleted elsewhere takes its work out of Downloads; one saved nowhere else leaves the library.
  void leaveDownloads(int galleryId) => dbWriter.write((db) {
    if (!onlyInDownloads(galleryId, db)) {
      db.execute(
        "DELETE FROM folder_works WHERE folder_id IN (SELECT id FROM folders WHERE sync_id = 'downloads') AND work_id IN (SELECT id FROM works WHERE gallery_id = ?)",
        [galleryId],
      );
      return;
    }
    TasteStore.record(TasteEventKind.remove, comicItem(galleryId), db);
    db.execute('DELETE FROM folder_works WHERE work_id IN (SELECT id FROM works WHERE gallery_id = ?)', [galleryId]);
    db.execute('DELETE FROM works WHERE gallery_id = ?', [galleryId]);
  });
}

/// Image-mode posts whose download is complete on this device, by `serverID:postID`, and the file
/// each one's address is kept in. The app's DownloadStore answers; the library asks when an image
/// leaves, and the viewer's image cache reads a downloaded image from it.
abstract final class DownloadedPosts {
  static bool Function(String postID) contains = _none;

  /// The downloaded file of the image at this address, when it is on the device.
  static String? Function(Uri address) file = _noFile;

  /// Images deleted from the Downloads folder, whose downloads go with them.
  static void Function(Set<String> postIDs)? deleted;

  static bool _none(String postID) => false;
  static String? _noFile(Uri address) => null;
}

/// Downloads in image mode: a downloaded image saved in no other folder is kept in the global
/// Downloads folder, so Saved shows it. An image is in one folder, so putting it in another takes it
/// out of Downloads; deleting it from another folder brings it back here; deleting it here deletes
/// the download too. An image only in Downloads is not a favorite: it is not counted as one and
/// never sent to a server's favorites. Its stored name is the comics folder's sentinel.
extension BooruStoreDownloads on BooruStore {
  static String? folderIn(SqlDatabase db, {required bool creating}) {
    if (db.exists('SELECT EXISTS(SELECT 1 FROM folders WHERE id = ?)', [BooruFolder.downloadsID])) return BooruFolder.downloadsID;
    if (!creating) return null;
    db.execute('INSERT INTO folders (id, name, color, position, server_id) VALUES (?, ?, ?, (SELECT COUNT(*) FROM folders), NULL)', [
      BooruFolder.downloadsID,
      AppDatabaseDownloads.name,
      FolderPalette.gray,
    ]);
    return BooruFolder.downloadsID;
  }

  static bool onlyInDownloads(String serverID, int postID, SqlDatabase db) =>
      db.value<String>('SELECT folder_id FROM favorites WHERE server_id = ? AND post_id = ?', [serverID, postID]) == BooruFolder.downloadsID;

  /// Whether a saved image is kept only for its download, not as a favorite.
  bool isOnlyInDownloads(BooruPost post) => database.read((db) => onlyInDownloads(post.serverID, post.postID, db));

  /// A downloaded image deleted from another folder goes to Downloads instead of leaving the
  /// library. True when it was moved; false when it should be deleted.
  static bool keepInDownloads(String serverID, int postID, SqlDatabase db) {
    if (!DownloadedPosts.contains('$serverID:$postID')) return false;
    final folder = db.value<String>('SELECT folder_id FROM favorites WHERE server_id = ? AND post_id = ?', [serverID, postID]);
    if (folder == null || folder == BooruFolder.downloadsID) return false;
    final downloads = folderIn(db, creating: true);
    db.execute('UPDATE favorites SET folder_id = ? WHERE server_id = ? AND post_id = ?', [downloads, serverID, postID]);
    return true;
  }

  /// Tells the downloads that these deleted images' files go too.
  static void announceDeleted(Set<String> ids) {
    final downloaded = {for (final id in ids) if (DownloadedPosts.contains(id)) id};
    if (downloaded.isNotEmpty) DownloadedPosts.deleted?.call(downloaded);
  }

  /// A finished download saved nowhere is kept in Downloads. Returns whether it was added.
  bool saveToDownloads(BooruPost post) {
    final added = database.write((db) {
      if (db.exists('SELECT EXISTS(SELECT 1 FROM favorites WHERE server_id = ? AND post_id = ?)', [post.serverID, post.postID])) return false;
      if (!db.exists('SELECT EXISTS(SELECT 1 FROM servers WHERE id = ?)', [post.serverID])) return false;
      final folder = folderIn(db, creating: true);
      db.execute('INSERT INTO favorites (server_id, post_id, payload, saved_at, folder_id) VALUES (?, ?, ?, ?, ?)', [
        post.serverID,
        post.postID,
        encodeSwiftJson(post.toJson()),
        unixSeconds(),
        folder,
      ]);
      return true;
    });
    if (added) refresh();
    return added;
  }

  /// A download deleted elsewhere: an image kept only in Downloads leaves the library; a favorite stays.
  void leaveDownloads(BooruPost post) {
    final removed = database.write((db) {
      if (!onlyInDownloads(post.serverID, post.postID, db)) return false;
      TasteStore.record(TasteEventKind.remove, BooruStore.tasteItem(post, db), db);
      db.execute('DELETE FROM favorites WHERE server_id = ? AND post_id = ?', [post.serverID, post.postID]);
      return true;
    });
    if (removed) refresh();
  }
}
