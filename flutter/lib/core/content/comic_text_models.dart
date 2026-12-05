import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pointycastle/export.dart' show ECPublicKey;

import '../addons/addon_market.dart';
import '../censor/censor_models.dart' show CensorModelFile;
import '../support/l10n.dart';
import '../support/privacy_settings.dart';

/// The comic lettering models offered on TEGNAL's file server for Android (`ComicTextModelListing`): a detector, the
/// recognizer's encoder and decoder as ONNX files, and the recognizer's vocabulary.
class ComicTextModelListing {
  const ComicTextModelListing({
    required this.id,
    required this.version,
    required this.title,
    required this.credit,
    required this.source,
    required this.license,
    required this.files,
  });

  /// Version 3 brought the text mask that sets translations in place; this app reads no older set.
  static const minimumVersion = 3;

  /// Every file the set needs, each exactly once; the native reader opens them by these names.
  static const fileNames = ['detector.onnx', 'ocr-encoder.onnx', 'ocr-decoder.onnx', 'vocab.txt'];

  final String id;
  final int version;
  final String title;

  /// Who made the models, shown with them.
  final String credit;
  final String source;
  final String license;
  final List<CensorModelFile> files;

  int get size => files.fold(0, (sum, file) => sum + file.size);

  static ComicTextModelListing? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], version = json['version'], files = json['files'];
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(id) || version is! int || version < minimumVersion || files is! List) return null;
    final read = [for (final file in files) ?CensorModelFile.fromJson(file)];
    if (read.length != files.length || read.length != fileNames.length) return null;
    final names = {for (final file in read) file.name};
    if (names.length != read.length || !fileNames.every(names.contains)) return null;
    return ComicTextModelListing(
      id: id,
      version: version,
      title: json['title'] is String ? json['title'] as String : id,
      credit: json['credit'] is String ? json['credit'] as String : '',
      source: json['source'] is String ? json['source'] as String : '',
      license: json['license'] is String ? json['license'] as String : '',
      files: read,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'version': version,
    'title': title,
    'credit': credit,
    'source': source,
    'license': license,
    'files': [for (final file in files) file.toJson()],
  };
}

class ComicTextError implements Exception {
  const ComicTextError(this.kind);
  final String kind;

  static const offline = ComicTextError('offline'), unsigned = ComicTextError('unsigned'), damaged = ComicTextError('damaged');

  String get description => switch (kind) {
    'offline' => L10n.text('The model server could not be reached. Check your connection and try again.'),
    'unsigned' => L10n.text('The list of models could not be confirmed as TEGNAL’s, so it is not shown. Try again later.'),
    _ => L10n.text('The downloaded model did not match the official copy, so it was not installed.'),
  };

  @override
  String toString() => 'ComicTextError($kind)';
}

/// The signed list (`ComicTextCatalog`): `{"payload", "signature"}` signed with the add-on market's key.
abstract final class ComicTextCatalog {
  static const format = 'tegnal-comic-text-models', schemaVersion = 1, maximumBytes = 64 * 1024;

  static List<ComicTextModelListing> open(List<int> file, ECPublicKey key) {
    final List<int> payload, signature;
    try {
      final envelope = jsonDecode(utf8.decode(file));
      payload = base64.decode((envelope as Map)['payload'] as String);
      signature = base64.decode(envelope['signature'] as String);
    } on Object {
      throw ComicTextError.unsigned;
    }
    if (payload.length > maximumBytes || !AddonMarket.isSigned(payload, signature, key)) throw ComicTextError.unsigned;
    final Object? top;
    try {
      top = jsonDecode(utf8.decode(payload));
    } on Object {
      throw ComicTextError.unsigned;
    }
    final version = top is Map ? top['schemaVersion'] : null;
    if (top is! Map || top['format'] != format || version is! int || version > schemaVersion || top['models'] is! List) {
      throw ComicTextError.unsigned;
    }
    return [for (final entry in top['models'] as List) ?ComicTextModelListing.fromJson(entry)];
  }
}

/// The installed set (`ComicTextModelFiles`): `<support>/ComicTextModels/current/` holds the four files and the
/// `installed.json` they came with.
class ComicTextModelFiles {
  ComicTextModelFiles(this.root);
  final Directory root;

  Directory get current => Directory('${root.path}/current');

  /// The installed set when all its files are still there.
  ComicTextModelListing? installed() {
    final record = File('${current.path}/installed.json');
    if (!record.existsSync()) return null;
    try {
      final listing = ComicTextModelListing.fromJson(jsonDecode(record.readAsStringSync()));
      if (listing == null || !ComicTextModelListing.fileNames.every((name) => File('${current.path}/$name').existsSync())) return null;
      return listing;
    } on Object {
      return null;
    }
  }

  /// A new folder beside the installed set, for files on their way in; one left by a download cut short goes.
  Directory staging() {
    if (root.existsSync()) {
      for (final old in root.listSync().whereType<Directory>()) {
        if (old.uri.pathSegments.lastWhere((part) => part.isNotEmpty).startsWith('staging-')) old.deleteSync(recursive: true);
      }
    }
    return Directory('${root.path}/staging-${DateTime.now().microsecondsSinceEpoch}')..createSync(recursive: true);
  }

  /// Puts a checked download in place of the older set.
  void install(Directory download, ComicTextModelListing listing) {
    File('${download.path}/installed.json').writeAsStringSync(jsonEncode(listing.toJson()));
    if (current.existsSync()) current.deleteSync(recursive: true);
    download.renameSync(current.path);
  }

  void remove() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  }
}

/// One rule for every reader (`ComicTextReader.needed(ai:)` on iOS): once downloaded, every page is read with the models
/// (Japanese with Manga OCR, other languages and image mode block by block, long strips in tiles; the native
/// `ComicTextReader.recognizer` decides), and AI translation needs them in every language and in image mode, so it waits
/// for them. Standard translation never asks for them.
abstract final class ComicTextPreferences {
  /// AI translation (`ai`) needs the models; standard translation does not.
  static bool needed({required bool ai}) => ai;

  /// Whether choosing AI (`ai`) or standard translation must first offer the download: the models are needed and this
  /// device has none. Without a model store (a platform without the models) nothing waits.
  static bool waits({required bool ai, ComicTextModelStore? store}) => needed(ai: ai) && store != null && store.installed == null;

  /// The settings row's value.
  static String status({required bool installed}) => L10n.text(installed ? 'Downloaded' : 'Not Downloaded');
}

enum ComicTextPhase { idle, loadingList, downloading, installing, failed }

/// The comic text models a person downloads in Translation settings (`ComicTextModelStore`).
class ComicTextModelStore extends ChangeNotifier {
  ComicTextModelStore({required this.files, ECPublicKey? key, Uri? catalogURL})
    : key = key ?? AddonMarket.publicKeyFrom(base64.decode(AddonMarket.livePublicKey)),
      catalogURL = catalogURL ?? AddonMarket.liveBase.resolve('models/comic-text-android.json'),
      installed = files.installed();

  static ComicTextModelStore? shared;

  /// The native reader's channel: image translation reads pages there, and drops the models' sessions when asked.
  static const _channel = MethodChannel('work.nextline.tegnal/translation');

  final ComicTextModelFiles files;
  final ECPublicKey key;
  final Uri catalogURL;

  ComicTextModelListing? installed;
  ComicTextModelListing? offered;
  ComicTextPhase phase = ComicTextPhase.idle;
  double progress = 0;
  String? failure;
  bool _working = false;
  bool _cancelled = false;

  bool get isBusy => _working;

  bool get updateAvailable {
    final mine = installed, latest = offered;
    return mine != null && latest != null && latest.version > mine.version;
  }

  /// The folder and version image translation reads pages with, when the models are here.
  ({String folder, int version})? get usable {
    final listing = installed;
    if (listing == null) return null;
    return (folder: files.current.path, version: listing.version);
  }

  void _set(ComicTextPhase kind, {double progress = 0, String? failure}) {
    phase = kind;
    this.progress = progress;
    this.failure = failure;
    notifyListeners();
  }

  Future<void> loadList() async {
    if (_working) return;
    _working = true;
    _set(ComicTextPhase.loadingList);
    try {
      offered = (await _fetchList()).firstOrNull;
      _set(ComicTextPhase.idle);
    } on ComicTextError catch (error) {
      _set(ComicTextPhase.failed, failure: error.description);
    } finally {
      _working = false;
      notifyListeners();
    }
  }

  Future<List<ComicTextModelListing>> _fetchList() async {
    final List<int> data;
    try {
      data = await AddonMarket.get(catalogURL, ComicTextCatalog.maximumBytes * 2);
    } on AddonMarketError catch (error) {
      throw error.kind == 'offline' ? ComicTextError.offline : ComicTextError.unsigned;
    } on Object {
      throw ComicTextError.offline;
    }
    return ComicTextCatalog.open(data, key);
  }

  /// Reads the list when it has not been read, then downloads the offered set, checks each file and installs it.
  Future<void> download() async {
    if (_working) return;
    _working = true;
    _cancelled = false;
    Directory? folder;
    try {
      _set(ComicTextPhase.loadingList);
      offered ??= (await _fetchList()).firstOrNull;
      final listing = offered;
      if (listing == null) throw ComicTextError.offline;
      _set(ComicTextPhase.downloading);
      folder = files.staging();
      var finished = 0;
      final total = listing.size <= 0 ? 1 : listing.size;
      for (final file in listing.files) {
        if (_cancelled) throw ComicTextError.offline;
        await _fetch(file, File('${folder.path}/${file.name}'), (received) {
          final done = (finished + received) / total;
          if (done - progress >= 0.005 || done == 1) _set(ComicTextPhase.downloading, progress: done);
        });
        finished += file.size;
      }
      _set(ComicTextPhase.installing, progress: 1);
      files.install(folder, listing);
      folder = null;
      await forgetSessions();
      installed = files.installed();
      _set(ComicTextPhase.idle);
    } on ComicTextError catch (error) {
      _set(_cancelled ? ComicTextPhase.idle : ComicTextPhase.failed, failure: _cancelled ? null : error.description);
    } on Object {
      _set(_cancelled ? ComicTextPhase.idle : ComicTextPhase.failed, failure: _cancelled ? null : ComicTextError.offline.description);
    } finally {
      if (folder != null && folder.existsSync()) folder.deleteSync(recursive: true);
      _working = false;
      notifyListeners();
    }
  }

  /// One file, its size and SHA-256 checked as it arrives.
  Future<void> _fetch(CensorModelFile file, File target, void Function(int received) progress) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    NetworkPrivacy.configure(client);
    try {
      final request = await client.getUrl(AddonMarket.liveBase.resolve(file.path)).timeout(const Duration(seconds: 30));
      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) throw ComicTextError.offline;
      final sink = target.openWrite();
      final digest = _DigestSink();
      final hashing = sha256.startChunkedConversion(digest);
      var received = 0;
      try {
        await for (final chunk in response.timeout(const Duration(seconds: 60))) {
          if (_cancelled) throw ComicTextError.offline;
          received += chunk.length;
          if (received > file.size) throw ComicTextError.damaged;
          hashing.add(chunk);
          sink.add(chunk);
          progress(received);
        }
      } finally {
        await sink.close();
      }
      hashing.close();
      if (received != file.size || digest.value.toString() != file.sha256) throw ComicTextError.damaged;
    } finally {
      client.close(force: true);
    }
  }

  void cancel() => _cancelled = true;

  Future<void> remove() async {
    _cancelled = true;
    files.remove();
    installed = null;
    await forgetSessions();
    notifyListeners();
  }

  /// The native reader lets go of the models it loaded, after any page it is reading.
  static Future<void> forgetSessions() async {
    try {
      await _channel.invokeMethod<void>('comicTextForget');
    } on Object {
      // Nothing was loaded, or this platform has no native reader.
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
