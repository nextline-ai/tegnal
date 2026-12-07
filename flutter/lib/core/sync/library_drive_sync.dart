import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:http/http.dart' as http;

import '../backup/backup_retention.dart';
import '../booru/booru_store.dart';
import '../storage/app_database.dart';
import '../storage/folder_rules.dart';
import '../support/app_platform.dart';
import '../support/l10n.dart';
import '../support/preferences.dart';
import '../support/swift_json.dart';
import 'desktop_google_auth.dart';
import 'library_sync_adapter.dart';
import 'library_sync_engine.dart';
import 'library_sync_record.dart';

export 'library_sync_engine.dart' show LibrarySyncAnswer, LibrarySyncHold, LibrarySyncHoldKind, LibrarySyncEngine;

/// The Google account Drive sync uses. Only its identity: tokens stay in the SDK.
class DriveAccount {
  const DriveAccount({required this.id, required this.email});
  final String id;
  final String email;
}

/// One sync document in the `TEGNAL` folder, or a folder inside it.
class DriveFile {
  const DriveFile({required this.id, required this.name, required this.size, required this.modified, this.isFolder = false});
  final String id;
  final String name;
  final int size;
  final String modified;
  final bool isFolder;
}

/// The account is signed out, or no longer grants Drive file access.
class DriveAuthorizationError implements Exception {
  const DriveAuthorizationError();
}

/// The account was chosen but Drive file access was not granted. Carries the SDK's code.
class DriveConsentError implements Exception {
  const DriveConsentError(this.reason);
  final String reason;
  @override
  String toString() => 'DriveConsentError($reason)';
}

/// A Drive request failed. Carries only the HTTP status, never a body or header.
class DriveRequestError implements Exception {
  const DriveRequestError(this.status);
  final int status;
  @override
  String toString() => 'DriveRequestError($status)';
}

/// Account and file access for library sync, so tests never contact Google.
abstract interface class DriveBackend {
  /// False when this build carries no OAuth client ID.
  bool get isConfigured;

  /// Restores a previously connected account without showing any UI. [known] is the account
  /// the app remembered when it connected; without it the backend finds the account itself.
  Future<DriveAccount?> restore({DriveAccount? known});

  /// Lets a person choose an account and grant Drive file access.
  Future<DriveAccount> connect();

  /// Signs out and revokes this app's access where the SDK can.
  Future<void> disconnect();

  /// The app-created, visible `TEGNAL` folder, made on first use.
  Future<String> folder();
  Future<List<DriveFile>> documents(String folder);
  Future<Uint8List> download(String fileID);

  /// Writes [name] in [folder], replacing [fileID] when given. Returns the file's ID.
  Future<String> upload(String folder, String name, Uint8List data, {String? fileID});
}

/// What the backup vault needs from the same Drive folder beyond library sync: other file names,
/// any content type, and removal. [GoogleDriveBackend] has it; the sync fakes do not need it.
abstract interface class DriveBackupFiles {
  /// The `.tegnalbackup` files in [folder].
  Future<List<DriveFile>> backupFiles(String folder);

  /// The devices' backup keep lists (`keep-<device>.json`) in [folder].
  Future<List<DriveFile>> backupKeepFiles(String folder);

  /// Every file and folder directly inside [folder] that this app can see, whatever its name.
  Future<List<DriveFile>> contents(String folder);

  /// Writes [data] as [name] in [folder], replacing [fileID] when given. Returns the file's ID.
  Future<String> uploadBackup(String folder, String name, Uint8List data, {String? fileID});
  Future<void> deleteFile(String fileID);
}

/// What taste-analysis sync needs from the same account: folders inside the `TEGNAL` folder
/// (`TasteSync` and one per analysis epoch), their `taste-*.json` files, and removal.
/// [GoogleDriveBackend] has it; the library sync fakes do not need it.
abstract interface class DriveTasteFiles {
  /// The folders directly inside [parent].
  Future<List<DriveFile>> folders(String parent);
  Future<String> createFolder(String parent, String name);

  /// The `taste-*.json` files directly inside [folder]; written with [DriveBackend.upload].
  Future<List<DriveFile>> tasteFiles(String folder);

  /// Removes a file, or a folder with everything in it.
  Future<void> deleteFile(String fileID);
}

/// Google Sign-In (Android's Credential Manager and authorization APIs) plus the Drive
/// REST API with the non-sensitive `drive.file` scope. Windows and Linux have no Google Sign-In
/// SDK: they sign in through the browser with [DesktopGoogleAuth] instead.
class GoogleDriveBackend implements DriveBackend, DriveBackupFiles, DriveTasteFiles {
  GoogleDriveBackend({String? serverClientID, http.Client? client, DesktopGoogleAuth? desktop})
    : _serverClientID = serverClientID ?? const String.fromEnvironment('GOOGLE_WEB_CLIENT_ID'),
      _client = client ?? http.Client(),
      _desktop = desktop ?? (AppPlatform.isDesktop ? DesktopGoogleAuth(scopes: scopes) : null);

  static const scopes = ['https://www.googleapis.com/auth/drive.file'];
  static const _folderType = 'application/vnd.google-apps.folder';
  static const _api = 'https://www.googleapis.com/drive/v3/files';
  static const _upload = 'https://www.googleapis.com/upload/drive/v3/files';

  final String _serverClientID;
  final http.Client _client;
  final DesktopGoogleAuth? _desktop;
  Future<void>? _initialized;
  DriveAccount? _account;
  String? _folder;

  @override
  bool get isConfigured => _desktop?.isConfigured ?? _serverClientID.isNotEmpty;

  Future<void> _initialize() => _initialized ??= GoogleSignIn.instance.initialize(serverClientId: _serverClientID);

  DriveAccount _identity(GoogleSignInAccount account) => DriveAccount(id: account.id, email: account.email);

  /// A Drive token for [account] through Android's authorization API alone, never Credential
  /// Manager, so it shows no sign-in sheet. Null when access was not granted (or was removed).
  Future<String?> _token(DriveAccount account) async {
    final data = await GoogleSignInPlatform.instance.clientAuthorizationTokensForScopes(
      ClientAuthorizationTokensForScopesParameters(
        request: AuthorizationRequestDetails(scopes: scopes, userId: account.id, email: account.email, promptIfUnauthorized: false),
      ),
    );
    return data?.accessToken;
  }

  @override
  Future<DriveAccount?> restore({DriveAccount? known}) async {
    if (!isConfigured) return null;
    if (_desktop case final desktop?) {
      // The saved sign-in is enough; its token is renewed when Drive is first used, so an offline start stays connected.
      final account = await desktop.restore();
      return _account = account == null ? null : DriveAccount(id: account.id, email: account.email);
    }
    await _initialize();
    if (known != null) {
      // The account connected before: its Drive access is checked quietly, with no sign-in.
      if (await _token(known) == null) return null;
      _account = known;
      return known;
    }
    // Connected before the app remembered the account: one lightweight sign-in finds it.
    final account = await GoogleSignIn.instance.attemptLightweightAuthentication();
    if (account == null) return null;
    // Restoring never asks for permission; an account without Drive access is not connected.
    if (await account.authorizationClient.authorizationForScopes(scopes) == null) return null;
    return _account = _identity(account);
  }

  @override
  Future<DriveAccount> connect() async {
    if (!isConfigured) throw const DriveAuthorizationError();
    if (_desktop case final desktop?) {
      final DesktopGoogleAccount account;
      try {
        account = await desktop.connect();
      } on DesktopSignInError catch (error) {
        throw DriveConsentError(error.reason);
      }
      _folder = null;
      return _account = DriveAccount(id: account.id, email: account.email);
    }
    await _initialize();
    final account = await GoogleSignIn.instance.authenticate(scopeHint: scopes);
    try {
      await account.authorizationClient.authorizeScopes(scopes);
    } on GoogleSignInException catch (error) {
      // The account was chosen; a failure granting Drive access is never a silent cancel.
      throw DriveConsentError('${error.code.name}${error.description == null ? '' : ' (${error.description})'}');
    }
    _folder = null;
    return _account = _identity(account);
  }

  @override
  Future<void> disconnect() async {
    _account = null;
    _folder = null;
    if (!isConfigured) return;
    if (_desktop case final desktop?) return desktop.disconnect();
    await _initialize();
    try {
      await GoogleSignIn.instance.disconnect();
    } on Object {
      // An offline device signs out locally; access can also be removed from the account.
      await GoogleSignIn.instance.signOut();
    }
  }

  Future<String> _bearer() async {
    final account = _account;
    if (account == null) throw const DriveAuthorizationError();
    if (_desktop case final desktop?) {
      try {
        return await desktop.accessToken();
      } on DesktopSignInError catch (error) {
        // Revoked or expired access signs out; anything else (Google busy, a 5xx) is a failed request to retry later.
        if (const {'invalid_grant', 'signed_out', 'invalid_client', 'unauthorized_client'}.contains(error.reason)) throw const DriveAuthorizationError();
        throw const DriveRequestError(503);
      }
    }
    final token = await _token(account);
    if (token == null) throw const DriveAuthorizationError();
    return token;
  }

  Future<http.Response> _send(Future<http.Response> Function(Map<String, String> headers) request) async {
    Map<String, String> headers(String token) => {'Authorization': 'Bearer $token'};
    var token = await _bearer();
    var response = await request(headers(token));
    if (response.statusCode == 401) {
      // A cached token can be stale; drop it once and ask again without prompting.
      if (_desktop case final desktop?) {
        desktop.invalidate(token);
      } else {
        await GoogleSignInPlatform.instance.clearAuthorizationToken(ClearAuthorizationTokenParams(accessToken: token));
      }
      token = await _bearer();
      response = await request(headers(token));
    }
    if (response.statusCode == 401 || response.statusCode == 403) throw const DriveAuthorizationError();
    if (response.statusCode >= 300) throw DriveRequestError(response.statusCode);
    return response;
  }

  static String _quoted(String value) => "'${value.replaceAll(r'\', r'\\').replaceAll("'", r"\'")}'";

  @override
  Future<String> folder() async {
    final cached = _folder;
    if (cached != null) return cached;
    // The oldest one: two devices connecting at the same moment may each make a folder, and both then settle on the
    // same one (docs/features/library-data-safety.md, rule 6).
    final query = Uri.parse(_api).replace(
      queryParameters: {
        'q': "name = 'TEGNAL' and mimeType = '$_folderType' and trashed = false",
        'fields': 'files(id)',
        'spaces': 'drive',
        'orderBy': 'createdTime',
      },
    );
    final found = jsonObject(jsonDecode((await _send((headers) => _client.get(query, headers: headers))).body)).list('files', jsonObject);
    if (found.isNotEmpty) return _folder = found.first.string('id');
    final created = await _send(
      (headers) => _client.post(
        Uri.parse(_api).replace(queryParameters: {'fields': 'id'}),
        headers: {...headers, 'Content-Type': 'application/json'},
        body: jsonEncode({'name': 'TEGNAL', 'mimeType': _folderType}),
      ),
    );
    return _folder = jsonObject(jsonDecode(created.body)).string('id');
  }

  @override
  Future<List<DriveFile>> documents(String folder) => _list(folder, (name) => name.startsWith('library-') && name.endsWith('.json'));

  @override
  Future<List<DriveFile>> backupFiles(String folder) => _list(folder, (name) => name.startsWith('tegnal_') && name.endsWith('.tegnalbackup'));

  @override
  Future<List<DriveFile>> backupKeepFiles(String folder) => _list(folder, (name) => BackupKeepList.deviceOf(name) != null);

  @override
  Future<List<DriveFile>> contents(String folder) async => [...await _list(folder, (_) => true), ...await _list(folder, (_) => true, folders: true)];

  @override
  Future<List<DriveFile>> folders(String parent) => _list(parent, (_) => true, folders: true);

  @override
  Future<String> createFolder(String parent, String name) async {
    final created = await _send(
      (headers) => _client.post(
        Uri.parse(_api).replace(queryParameters: {'fields': 'id'}),
        headers: {...headers, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'name': name,
          'mimeType': _folderType,
          'parents': [parent],
        }),
      ),
    );
    return jsonObject(jsonDecode(created.body)).string('id');
  }

  @override
  Future<List<DriveFile>> tasteFiles(String folder) => _list(folder, (name) => name.startsWith('taste-') && name.endsWith('.json'));

  @override
  Future<void> deleteFile(String fileID) async {
    final uri = Uri.parse('$_api/${Uri.encodeComponent(fileID)}');
    await _send((headers) => _client.delete(uri, headers: headers));
  }

  /// The files (or, with [folders], the folders) directly inside [folder] whose names are [wanted].
  Future<List<DriveFile>> _list(String folder, bool Function(String name) wanted, {bool folders = false}) async {
    final result = <DriveFile>[];
    String? page;
    do {
      final uri = Uri.parse(_api).replace(
        queryParameters: {
          'q': "${_quoted(folder)} in parents and trashed = false and mimeType ${folders ? '=' : '!='} '$_folderType'",
          'fields': 'nextPageToken,files(id,name,size,modifiedTime)',
          'pageSize': '100',
          'pageToken': ?page,
        },
      );
      final body = jsonObject(jsonDecode((await _send((headers) => _client.get(uri, headers: headers))).body));
      for (final file in body.list('files', jsonObject)) {
        final name = file.string('name');
        if (!wanted(name)) continue;
        result.add(
          DriveFile(
            id: file.string('id'),
            name: name,
            size: int.tryParse(file.stringOrNull('size') ?? '') ?? 0,
            modified: file.stringOrNull('modifiedTime') ?? '',
            isFolder: folders,
          ),
        );
      }
      page = body.stringOrNull('nextPageToken');
    } while (page != null);
    return result;
  }

  @override
  Future<Uint8List> download(String fileID) async {
    final uri = Uri.parse('$_api/${Uri.encodeComponent(fileID)}').replace(queryParameters: {'alt': 'media'});
    return (await _send((headers) => _client.get(uri, headers: headers))).bodyBytes;
  }

  @override
  Future<String> upload(String folder, String name, Uint8List data, {String? fileID}) => _write(folder, name, data, 'application/json', fileID);

  @override
  Future<String> uploadBackup(String folder, String name, Uint8List data, {String? fileID}) => _write(folder, name, data, 'application/octet-stream', fileID);

  Future<String> _write(String folder, String name, Uint8List data, String mimeType, String? fileID) async {
    if (fileID != null) {
      final uri = Uri.parse('$_upload/${Uri.encodeComponent(fileID)}').replace(queryParameters: {'uploadType': 'media', 'fields': 'id'});
      final response = await _send((headers) => _client.patch(uri, headers: {...headers, 'Content-Type': mimeType}, body: data));
      return jsonObject(jsonDecode(response.body)).string('id');
    }
    const boundary = 'tegnal-library-sync';
    final metadata = jsonEncode({
      'name': name,
      'parents': [folder],
      'mimeType': mimeType,
    });
    final body = BytesBuilder()
      ..add(utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n$metadata\r\n--$boundary\r\nContent-Type: $mimeType\r\n\r\n'))
      ..add(data)
      ..add(utf8.encode('\r\n--$boundary--'));
    final uri = Uri.parse(_upload).replace(queryParameters: {'uploadType': 'multipart', 'fields': 'id'});
    final response = await _send(
      (headers) => _client.post(uri, headers: {...headers, 'Content-Type': 'multipart/related; boundary=$boundary'}, body: body.toBytes()),
    );
    return jsonObject(jsonDecode(response.body)).string('id');
  }
}

/// What a pass read from Drive (`CloudLibraryFiles.ReadState`).
class DriveReadState {
  final documents = <LibrarySyncDocument>[];
  int unreadableFiles = 0;
  int storedBytes = 0;
  int documentCount = 0;
}

/// Google Drive as the carrier of this device's sync record ([LibrarySyncEngine]). Each device writes its own
/// `library-<device>.json` into the `TEGNAL` folder and reads every other device's; independent additions merge,
/// and timestamped removals persist so an offline device cannot resurrect deleted items. Off until a person
/// connects an account. See docs/features/library-data-safety.md.
class LibraryDriveSync extends ChangeNotifier {
  LibraryDriveSync({
    required this.backend,
    required this.database,
    required this.booru,
    required this.defaults,
    required this.booruDefaults,
    required this.directory,
    this.onApplied,
    this.interval = const Duration(seconds: 60),
  }) : _enabled = defaults.boolean(enabledKey) ?? false {
    // The installation ID lives beside the record, which device backups leave out, so a
    // restored or transferred device writes its own document instead of another's.
    final file = File('${directory.path}/installation');
    var installation = file.existsSync() ? file.readAsStringSync().trim() : '';
    if (installation.isEmpty) {
      installation = uuidString();
      directory.createSync(recursive: true);
      file.writeAsStringSync(installation);
    }
    _device = _digest(utf8.encode(installation));
    engine = LibrarySyncEngine(directory: directory, device: _device, defaults: defaults, legacyLedger: _legacyLedger);
    _status = !backend.isConfigured
        ? L10n.text('Google Drive backup is coming soon. For now, back up manually to a local file in Library Management.')
        : _enabled
        ? L10n.text('Waiting for Google Drive')
        : L10n.text('Sync Off');
  }

  static const enabledKey = 'drive.librarySyncEnabled';

  /// Set once a person connects a Google account and cleared when they disconnect. Without it
  /// the app never contacts Google Sign-In, so a fresh install shows no account prompt.
  static const connectedKey = 'drive.accountConnected';

  /// The connected account's ID and email, so a launch restores it without a sign-in sheet.
  static const accountKey = 'drive.account';

  DriveAccount? get _remembered {
    final Object? value;
    try {
      value = jsonDecode(defaults.string(accountKey) ?? '');
    } on FormatException {
      return null;
    }
    if (value is! Map || value['id'] is! String || value['email'] is! String) return null;
    return DriveAccount(id: value['id'] as String, email: value['email'] as String);
  }

  void _remember(DriveAccount? account) =>
      account == null ? defaults.remove(accountKey) : defaults.set(accountKey, jsonEncode({'id': account.id, 'email': account.email}));

  /// Set by a restore (`UpdateBackup.libraryReplacedKey`); the next sync sends the restored library as the newest
  /// state. It stays until a pass has recorded it, across launches (rule 3).
  static const replacedKey = LibrarySyncEngine.replacedKey;

  final DriveBackend backend;
  final AppDatabase database;
  final BooruStore booru;
  final Preferences defaults;
  final Preferences booruDefaults;

  /// Holds the installation ID and this device's sync record (`library-ledger.json`). The app passes
  /// `<files>/drive-sync`, which device backups exclude.
  final Directory directory;

  /// Runs after remote changes were written: reload synced preferences and screens.
  final void Function()? onApplied;

  /// Runs after each pass while sync is on, as the native app follows every library pass with
  /// taste-analysis sync. Set once the taste controller exists.
  Future<void> Function()? afterSync;
  final Duration interval;

  /// This device's one sync record: capture, merge, holds and apply.
  late final LibrarySyncEngine engine;

  late final String _device;
  String _status = '';
  bool _syncing = false;
  bool _enabled;
  DateTime? _lastSynced;
  int? _documentBytes;
  int? _cloudBytes;
  int _cloudDocumentCount = 0;
  DriveAccount? _account;
  String? _folderID;
  String? _ownFileID;
  int _accessGeneration = 0;

  /// The record revision each account last received.
  final _posted = <String, int>{};
  final _downloads = <String, (String, LibrarySyncDocument)>{};
  Timer? _timer;
  bool _active = false;

  String get status => _status;
  bool get syncing => _syncing;
  bool get isConfigured => backend.isConfigured;
  DateTime? get lastSynced => _lastSynced;
  int? get documentBytes => _documentBytes;
  int? get cloudBytes => _cloudBytes;
  int get cloudDocumentCount => _cloudDocumentCount;
  DriveAccount? get account => _account;
  bool get enabled => _enabled;

  /// A large removal waiting for the person (rule 4); nothing is applied or sent until it is answered.
  LibrarySyncHold? get hold => engine.hold;

  /// This installation's name in document names (`library-<device>.json`).
  String get device => _device;

  set enabled(bool value) {
    _enabled = value;
    defaults.set(enabledKey, value);
    if (!value) {
      _invalidateAccess();
      engine.dismissHold();
      _status = L10n.text('Sync Off');
    } else if (!_syncing) {
      _status = L10n.text('Waiting for Google Drive');
    }
    _schedule();
    notifyListeners();
  }

  /// The record this device kept for the current account before the record was one per device.
  File? _legacyLedger() {
    final account = _account;
    return account == null ? null : File('${directory.path}/drive-sync-${_digest(utf8.encode(account.id))}.json');
  }

  /// After everything the app kept in Drive was deleted: sync goes off, and the sync record is reset, so turning
  /// sync on later joins from what this device holds. The account and this installation's ID stay.
  void forgetDriveData() {
    enabled = false;
    _documentBytes = null;
    _lastSynced = null;
    LibrarySyncEngine.resetRecord(directory);
    engine.forget();
    notifyListeners();
  }

  /// Restoring a backup changes both databases; the next pass captures a fresh snapshot and posts again.
  void libraryRestored() {
    engine.libraryRestored();
    _posted.clear();
  }

  // Installs from before the flag kept sync on only after connecting.
  bool get _connected => (defaults.boolean(connectedKey) ?? false) || _enabled;

  /// Whether a person ever connected Google Drive here (and has not disconnected since).
  bool get hasConnected => _connected;

  /// Set once the app suggested Google Drive (onboarding's page or the one-time prompt), so
  /// it is never suggested again; Settings stays the way in.
  static const suggestedKey = 'drive.suggested';
  bool get wasSuggested => defaults.boolean(suggestedKey) ?? false;
  void markSuggested() => defaults.set(suggestedKey, true);

  /// Whether to suggest Google Drive to someone who has not connected it.
  bool get shouldSuggest => isConfigured && !_connected && !wasSuggested;

  /// Finds a previously connected account without asking anything.
  Future<void> restore() async {
    if (!isConfigured || !_connected) return;
    try {
      _adopt(await backend.restore(known: _remembered));
    } on Object {
      _account = null;
    }
    if (_account == null && _enabled) _status = L10n.text('Sign in to Google to sync.');
    notifyListeners();
  }

  /// The account the backend found. The account remembered here must be the one signed in to Google on this
  /// device (rule 6): a remembered account naming another one never sends this library into that account's Drive.
  void _adopt(DriveAccount? restored) {
    final remembered = _remembered;
    if (restored != null && remembered != null && restored.id != remembered.id) {
      _account = null;
      return;
    }
    _account = restored;
    if (restored != null) _remember(restored);
  }

  /// Asks for an account and Drive access, then turns sync on and runs a first pass.
  /// Returns an error to show, or null; a cancelled choice changes nothing.
  Future<String?> connect() async {
    if (!isConfigured) return L10n.text('Google Drive backup is coming soon. For now, back up manually to a local file in Library Management.');
    try {
      _account = await backend.connect();
      defaults.set(connectedKey, true);
      _remember(_account);
    } on DriveConsentError catch (error) {
      debugPrint('Google Drive access: ${error.reason}');
      return L10n.text('Unable to connect Google Account: %@', [error.reason]);
    } on DesktopSignInCancelled {
      return null;
    } on GoogleSignInException catch (error) {
      if (error.code == GoogleSignInExceptionCode.canceled) return null;
      debugPrint('Google sign-in: ${error.code.name} ${error.description ?? ''}');
      return L10n.text('Unable to connect Google Account: %@', [error.code.name]);
    } on Object catch (error) {
      debugPrint('Google Drive connect: $error');
      return L10n.text('Unable to connect Google Account: %@', [L10n.text('Unable to sync now. Your data is saved on this device.')]);
    }
    _invalidateAccess();
    enabled = true;
    await synchronize();
    return null;
  }

  /// Stops syncing and signs out. Data here and in Drive stays.
  Future<void> disconnect() async {
    enabled = false;
    _account = null;
    defaults.remove(connectedKey);
    _remember(null);
    notifyListeners();
    try {
      await backend.disconnect();
    } on Object {
      // The account can also be removed from the app's connected access later.
    }
  }

  /// The person's answer to [hold]; a pass runs at once with it. "Remove Them" makes a backup first.
  Future<void> answer(LibrarySyncAnswer answer, {Future<void> Function()? backUp}) async {
    if (engine.hold == null) return;
    if (answer == LibrarySyncAnswer.removeThem && backUp != null) {
      try {
        // What is about to go is kept in a backup first.
        await backUp();
      } on Object catch (error) {
        debugPrint('Backup before removing synced items failed: $error');
      }
    }
    engine.accept(answer);
    notifyListeners();
    await synchronize();
  }

  /// Syncs every [interval] while the app is in front and sync is on.
  void setActive(bool active) {
    _active = active;
    _schedule();
    if (active && _enabled) unawaited(synchronize());
  }

  void _schedule() {
    _timer?.cancel();
    _timer = _active && _enabled ? Timer.periodic(interval, (_) => synchronize()) : null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _invalidateAccess() {
    _accessGeneration += 1;
    _folderID = null;
    _ownFileID = null;
    _downloads.clear();
    _posted.clear();
    _cloudBytes = null;
    _cloudDocumentCount = 0;
  }

  Future<void> synchronize() async {
    if (!_enabled || _syncing || !isConfigured) return;
    _syncing = true;
    notifyListeners();
    try {
      await _synchronize();
    } on DriveAuthorizationError {
      if (_enabled) {
        _account = null;
        _invalidateAccess();
        _status = L10n.text('Sign in to Google to sync.');
      }
    } on Object catch (error) {
      debugPrint('Google Drive sync: $error');
      if (_enabled) _status = L10n.text('Unable to sync now. Your data is saved on this device.');
    } finally {
      _syncing = false;
      notifyListeners();
    }
    final after = afterSync;
    if (after != null && _enabled) await after();
  }

  Future<void> _synchronize() async {
    if (_account == null && _connected) _adopt(await backend.restore(known: _remembered));
    final account = _account, remembered = _remembered;
    // The stored account must be the signed-in one (rule 6).
    if (account == null || (remembered != null && remembered.id != account.id)) {
      _account = null;
      _invalidateAccess();
      _status = L10n.text('Sign in to Google to sync.');
      return;
    }
    final generation = _accessGeneration;
    bool current() => generation == _accessGeneration && _enabled && _account?.id == account.id;

    final folder = await backend.folder();
    if (_folderID != folder) {
      _folderID = folder;
      _ownFileID = null;
      _downloads.clear();
    }
    final incoming = await _read(folder);
    if (!current()) return;
    _cloudBytes = incoming.storedBytes;
    _cloudDocumentCount = incoming.documentCount;

    // A fresh snapshot after the downloads, so edits made meanwhile win.
    final adapter = LibrarySyncAdapter(manga: database, booru: booru, mangaDefaults: defaults, booruDefaults: booruDefaults);
    final ready = await engine.pass(
      adapter,
      incoming.documents,
      repair: () {
        // Older documents may still carry the shared import destination; the repair goes out too.
        booru.organizeLegacyImports();
        database.adoptLegacyRules();
      },
      applied: () {
        booru.refresh();
        onApplied?.call();
      },
    );
    if (!ready) {
      if (_enabled) _status = L10n.text('Waiting for your answer. Nothing is synced until then.');
      return;
    }
    if (!current()) return;
    if (_posted[account.id] != engine.revision) {
      final sent = engine.revision;
      final data = LibrarySyncDocument(changes: engine.changes).encode();
      await _post(folder, data);
      if (!current()) return;
      _documentBytes = data.length;
      _posted[account.id] = sent;
    }
    if (incoming.unreadableFiles > 0) {
      _status = L10n.text('Some Google Drive files could not be read. Other changes were merged. Try syncing again.');
    } else {
      _lastSynced = DateTime.now();
      _status = L10n.text('Google Drive Sync On');
    }
  }

  /// Writes this device's document. One deleted meanwhile (Delete All Google Drive Data on another device, or by
  /// hand) is written anew instead of failing every pass (rule 6).
  Future<void> _post(String folder, Uint8List data) async {
    final name = 'library-$_device.json';
    try {
      _ownFileID = await backend.upload(folder, name, data, fileID: _ownFileID);
    } on DriveRequestError catch (error) {
      if (error.status != 404 || _ownFileID == null) rethrow;
      _ownFileID = null;
      _ownFileID = await backend.upload(folder, name, data);
    }
  }

  /// Reads every device's document; a file unchanged since the last pass is not downloaded again.
  Future<DriveReadState> _read(String folder) async {
    final state = DriveReadState();
    final present = <String>{};
    for (final file in await backend.documents(folder)) {
      state.storedBytes += file.size;
      state.documentCount += 1;
      present.add(file.id);
      if (file.name == 'library-$_device.json') _ownFileID ??= file.id;
      try {
        final cached = _downloads[file.id];
        if (cached != null && cached.$1 == file.modified && file.modified.isNotEmpty) {
          state.documents.add(cached.$2);
          continue;
        }
        if (file.size > LibrarySyncDocument.maximumBytes) throw const LibrarySyncError();
        final document = LibrarySyncDocument.decode(await backend.download(file.id));
        _downloads[file.id] = (file.modified, document);
        state.documents.add(document);
      } on DriveAuthorizationError {
        rethrow;
      } on Object {
        // One interrupted peer file must not block every healthy device.
        state.unreadableFiles += 1;
      }
    }
    _downloads.removeWhere((id, _) => !present.contains(id));
    return state;
  }

  static String _digest(List<int> data) => sha256.convert(data).toString();
}
