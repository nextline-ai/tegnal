import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/export.dart' show ECPublicKey;

import '../addons/addon_market.dart';
import '../support/l10n.dart';
import '../support/privacy_settings.dart';
import 'censor_engine.dart';
import 'censor_settings.dart';

/// One file of a model, as the signed list names it.
class CensorModelFile {
  const CensorModelFile({required this.name, required this.path, required this.size, required this.sha256});
  final String name;
  final String path;
  final int size;
  final String sha256;

  static CensorModelFile? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = json['name'], path = json['path'], size = json['size'], digest = json['sha256'];
    if (name is! String || path is! String || size is! int || digest is! String) return null;
    // Only plain relative paths inside the bucket, never one that climbs out of it.
    if (path.startsWith('/') || path.contains('..') || name.contains('/') || name.contains('..')) return null;
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) || size <= 0) return null;
    return CensorModelFile(name: name, path: path, size: size, sha256: digest);
  }

  Map<String, Object?> toJson() => {'name': name, 'path': path, 'size': size, 'sha256': sha256};
}

/// A detection model in the signed list (`CensorModelListing`). Android's list (`censor-android.json`) names one ONNX file.
class CensorModelListing {
  const CensorModelListing({
    required this.id,
    required this.version,
    required this.title,
    required this.credit,
    required this.source,
    required this.license,
    required this.inputSize,
    required this.classes,
    required this.files,
    this.threshold,
    this.masks,
  });

  final String id;
  final int version;
  final String title;
  final String credit;
  final String source;
  final String license;
  final int inputSize;
  final List<String> classes;
  final List<CensorModelFile> files;
  final double? threshold;
  final bool? masks;

  int get size => files.fold(0, (sum, file) => sum + file.size);

  static CensorModelListing? fromJson(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], version = json['version'], inputSize = json['inputSize'], classes = json['classes'], files = json['files'];
    if (id is! String || !RegExp(r'^[a-z0-9-]{1,64}$').hasMatch(id) || version is! int || inputSize is! int) return null;
    if (classes is! List || files is! List || inputSize < 32 || inputSize > 2048) return null;
    final read = [for (final file in files) ?CensorModelFile.fromJson(file)];
    if (read.isEmpty || read.length != files.length) return null;
    final threshold = json['threshold'];
    return CensorModelListing(
      id: id,
      version: version,
      title: json['title'] is String ? json['title'] as String : id,
      credit: json['credit'] is String ? json['credit'] as String : '',
      source: json['source'] is String ? json['source'] as String : '',
      license: json['license'] is String ? json['license'] as String : '',
      inputSize: inputSize,
      classes: [
        for (final name in classes)
          if (name is String) name,
      ],
      files: read,
      threshold: threshold is num ? threshold.toDouble() : null,
      masks: json['masks'] is bool ? json['masks'] as bool : null,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'version': version,
    'title': title,
    'credit': credit,
    'source': source,
    'license': license,
    'inputSize': inputSize,
    'classes': classes,
    'files': [for (final file in files) file.toJson()],
    'threshold': ?threshold,
    'masks': ?masks,
  };
}

class CensorError implements Exception {
  const CensorError(this.kind);
  final String kind;

  static const offline = CensorError('offline'), unsigned = CensorError('unsigned'), damaged = CensorError('damaged');
  static const modelMissing = CensorError('modelMissing'), unreadableImage = CensorError('unreadableImage'), modelFailed = CensorError('modelFailed');

  String get description => switch (kind) {
    'offline' => L10n.text('The add-on server could not be reached. Check your connection and try again.'),
    'unsigned' => L10n.text('The list of official add-ons could not be confirmed as TEGNAL’s, so it is not shown. Try again later.'),
    'modelMissing' => L10n.text('Download a detection model in Settings to view images with Censor on.'),
    'unreadableImage' => L10n.text('This image could not be read for censoring.'),
    'modelFailed' => L10n.text('The detection model could not check this image.'),
    _ => L10n.text('The model file was damaged on the way. Try again.'),
  };

  @override
  String toString() => 'CensorError($kind)';
}

/// The signed list of models (`CensorCatalog`): `{"payload", "signature"}` signed with the add-on market's key.
abstract final class CensorCatalog {
  static const format = 'tegnal-censor-models';
  static const maximumBytes = 64 * 1024;

  static List<CensorModelListing> open(List<int> file, ECPublicKey key) {
    final List<int> payload, signature;
    try {
      final envelope = jsonDecode(utf8.decode(file));
      payload = base64.decode((envelope as Map)['payload'] as String);
      signature = base64.decode(envelope['signature'] as String);
    } on Object {
      throw CensorError.unsigned;
    }
    if (payload.length > maximumBytes || !AddonMarket.isSigned(payload, signature, key)) throw CensorError.unsigned;
    final Object? top;
    try {
      top = jsonDecode(utf8.decode(payload));
    } on Object {
      throw CensorError.unsigned;
    }
    if (top is! Map || top['format'] != format || top['models'] is! List) throw CensorError.unsigned;
    final seen = <String>{};
    return [
      for (final entry in top['models'] as List)
        if (CensorModelListing.fromJson(entry) case final listing? when seen.add(listing.id)) listing,
    ];
  }
}

/// Where models live on the device: `<support>/CensorModels/<id>/v<version>/model.onnx` and `installed.json` beside it.
class CensorModelFiles {
  CensorModelFiles(this.root);
  final Directory root;

  static Future<CensorModelFiles> standard() async => CensorModelFiles(Directory('${(await getApplicationSupportDirectory()).path}/CensorModels'));

  File _record(String id) => File('${root.path}/$id/installed.json');

  /// The ONNX file of an installed model.
  File modelFile(CensorModelListing listing) => File('${root.path}/${listing.id}/v${listing.version}/model.onnx');

  List<CensorModelListing> installed() {
    if (!root.existsSync()) return [];
    final result = <CensorModelListing>[];
    for (final folder in root.listSync().whereType<Directory>()) {
      final record = File('${folder.path}/installed.json');
      if (!record.existsSync()) continue;
      try {
        final listing = CensorModelListing.fromJson(jsonDecode(record.readAsStringSync()));
        if (listing != null && modelFile(listing).existsSync()) result.add(listing);
      } on Object {
        continue;
      }
    }
    result.sort((a, b) => a.id.compareTo(b.id));
    return result;
  }

  /// Moves a downloaded, checked file into place and records it; an older version goes.
  void install(File downloaded, CensorModelListing listing) {
    final folder = Directory('${root.path}/${listing.id}');
    if (folder.existsSync()) folder.deleteSync(recursive: true);
    final target = modelFile(listing);
    target.parent.createSync(recursive: true);
    downloaded.copySync(target.path);
    downloaded.deleteSync();
    _record(listing.id).writeAsStringSync(jsonEncode(listing.toJson()));
  }

  void remove(String id) {
    final folder = Directory('${root.path}/$id');
    if (folder.existsSync()) folder.deleteSync(recursive: true);
  }
}

enum CensorModelPhaseKind { idle, loadingList, downloading, installing, failed }

/// The models offered and installed, and the one download at a time (`CensorModelStore`).
class CensorModelStore extends ChangeNotifier {
  CensorModelStore({required this.files, ECPublicKey? key, Uri? catalogURL})
    : key = key ?? AddonMarket.publicKeyFrom(base64.decode(AddonMarket.livePublicKey)),
      catalogURL = catalogURL ?? AddonMarket.liveBase.resolve('models/censor-android.json'),
      installed = files.installed();

  static CensorModelStore? shared;

  final CensorModelFiles files;
  final ECPublicKey key;
  final Uri catalogURL;

  List<CensorModelListing> installed;
  List<CensorModelListing> available = [];
  CensorModelPhaseKind phase = CensorModelPhaseKind.idle;
  String? phaseModel;
  double progress = 0;
  String? failure;
  bool _cancelled = false;
  bool _working = false;

  /// Every model to show: the list's order, then installed ones the list no longer offers.
  List<CensorModelListing> get models => [
    for (final offered in available) installedCopy(offered)?.let((mine) => mine.version >= offered.version ? mine : offered) ?? offered,
    for (final mine in installed)
      if (!available.any((offered) => offered.id == mine.id)) mine,
  ];

  CensorModelListing? installedCopy(CensorModelListing listing) => installed.where((mine) => mine.id == listing.id).firstOrNull;

  bool updateAvailable(CensorModelListing listing) {
    final mine = installedCopy(listing);
    final offered = available.where((other) => other.id == listing.id).firstOrNull;
    return mine != null && offered != null && offered.version > mine.version;
  }

  List<CensorModelListing> get missing => [
    for (final offered in available)
      if (installedCopy(offered) == null) offered,
  ];

  bool get isBusy => _working;

  void _set(CensorModelPhaseKind kind, {String? model, double progress = 0, String? failure}) {
    phase = kind;
    phaseModel = model;
    this.progress = progress;
    this.failure = failure;
    notifyListeners();
  }

  Future<void> loadList() async {
    if (_working) return;
    _working = true;
    _set(CensorModelPhaseKind.loadingList);
    try {
      available = await _fetchList();
      _set(CensorModelPhaseKind.idle);
    } on CensorError catch (error) {
      _set(CensorModelPhaseKind.failed, failure: error.description);
    } finally {
      _working = false;
      notifyListeners();
    }
  }

  Future<List<CensorModelListing>> _fetchList() async {
    final List<int> data;
    try {
      data = await AddonMarket.get(catalogURL, CensorCatalog.maximumBytes * 2);
    } on AddonMarketError catch (error) {
      throw error.kind == 'offline' ? CensorError.offline : CensorError.unsigned;
    } on Object {
      throw CensorError.offline;
    }
    return CensorCatalog.open(data, key);
  }

  /// Downloads these models one after another, reading the list first when it has not been read; a failure stops the rest.
  /// Then, when asked and a model is here, Censor turns on (the chatbots' censor card).
  Future<void> download(List<CensorModelListing> listings, {bool thenEnable = false}) async {
    if (_working) return;
    _working = true;
    _cancelled = false;
    try {
      if (available.isEmpty) {
        _set(CensorModelPhaseKind.loadingList);
        available = await _fetchList();
      }
      final wanted = listings.isEmpty
          ? missing
          : [for (final listing in listings) available.where((offered) => offered.id == listing.id).firstOrNull ?? listing];
      for (final listing in wanted) {
        if (_cancelled) break;
        await _install(listing);
      }
      _set(CensorModelPhaseKind.idle);
      if (thenEnable && installed.isNotEmpty) {
        final state = CensorState.shared;
        state?.replace(state.settings.copyWith(enabled: true));
      }
    } on CensorError catch (error) {
      _set(_cancelled ? CensorModelPhaseKind.idle : CensorModelPhaseKind.failed, failure: _cancelled ? null : error.description);
    } on Object {
      _set(_cancelled ? CensorModelPhaseKind.idle : CensorModelPhaseKind.failed, failure: _cancelled ? null : CensorError.offline.description);
    } finally {
      _working = false;
      notifyListeners();
    }
  }

  void cancel() => _cancelled = true;

  Future<void> _install(CensorModelListing listing) async {
    final file = listing.files.first;
    _set(CensorModelPhaseKind.downloading, model: listing.id);
    final temporary = File('${Directory.systemTemp.path}/censor-${DateTime.now().microsecondsSinceEpoch}.onnx');
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
      NetworkPrivacy.configure(client);
      final request = await client.getUrl(AddonMarket.liveBase.resolve(file.path)).timeout(const Duration(seconds: 30));
      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) throw CensorError.offline;
      final sink = temporary.openWrite();
      final digest = _DigestSink();
      final hashing = sha256.startChunkedConversion(digest);
      var received = 0;
      try {
        await for (final chunk in response.timeout(const Duration(seconds: 60))) {
          if (_cancelled) throw CensorError.offline;
          received += chunk.length;
          if (received > file.size) throw CensorError.damaged;
          hashing.add(chunk);
          sink.add(chunk);
          final done = received / file.size;
          if (done - progress >= 0.01 || done == 1) _set(CensorModelPhaseKind.downloading, model: listing.id, progress: done);
        }
      } finally {
        await sink.close();
        client.close(force: true);
      }
      hashing.close();
      if (received != file.size || digest.value.toString() != file.sha256) throw CensorError.damaged;
      _set(CensorModelPhaseKind.installing, model: listing.id, progress: 1);
      files.install(temporary, listing);
      await CensorEngine.forgetSessions();
      installed = files.installed();
    } finally {
      if (temporary.existsSync()) temporary.deleteSync();
    }
  }

  /// Deleting the last model also turns Censor off: nothing could cover images without one.
  /// A character holding the censor keeps the models; deleting one would drop the window.
  Future<void> remove(CensorModelListing listing) async {
    if (CensorState.shared?.locked == true) return;
    files.remove(listing.id);
    installed = files.installed();
    await CensorEngine.forgetSessions();
    if (installed.isEmpty) {
      final state = CensorState.shared;
      state?.edit(state.settings.copyWith(enabled: false));
    }
    notifyListeners();
  }

  /// What is downloading right now, for rows that do not show the model itself.
  String? progressText(String Function(String id) name) => switch (phase) {
    CensorModelPhaseKind.downloading => L10n.text('Downloading %@… %@', [name(phaseModel ?? ''), '${(progress * 100).round()}%']),
    CensorModelPhaseKind.installing => L10n.text('Preparing %@…', [name(phaseModel ?? '')]),
    _ => null,
  };
}

extension<T extends Object> on T {
  R let<R>(R Function(T) f) => f(this);
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
