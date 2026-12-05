// The comic text models' signed list, the installed set on disk, which works need them, and the
// settings page and reader prompt that download them.

import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/content/comic_text_models.dart';
import 'package:tegnal/core/content/manga_urls.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/presentation/content/comic_text_settings_view.dart';
import 'package:tegnal/presentation/content/image_translation.dart';
import 'package:tegnal/presentation/design/ios_controls.dart';

import '../../support/addon_market_fixtures.dart';

const _digest = '0000000000000000000000000000000000000000000000000000000000000000';

Map<String, Object?> _file(String name, {int size = 10}) => {'name': name, 'path': 'models/comic-text/1/$name', 'size': size, 'sha256': _digest};

Map<String, Object?> _listing({int version = 3, List<String> names = ComicTextModelListing.fileNames, String id = 'comic-text'}) => {
  'id': id,
  'version': version,
  'title': 'Comic Text Detector + Manga OCR',
  'credit': 'ogkalu (detector), kha-white (Manga OCR)',
  'source': 'https://huggingface.co/kha-white/manga-ocr-base',
  'license': 'Apache-2.0',
  'files': [for (final name in names) _file(name)],
};

List<int> _envelope(TestSigningKey key, Map<String, Object?> payload, {TestSigningKey? signer}) {
  final data = utf8.encode(jsonEncode(payload));
  return utf8.encode(jsonEncode({'payload': base64.encode(data), 'signature': base64.encode((signer ?? key).sign(data))}));
}

Map<String, Object?> _catalog(List<Map<String, Object?>> models, {String format = ComicTextCatalog.format, int schemaVersion = 1}) =>
    {'format': format, 'schemaVersion': schemaVersion, 'models': models};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final key = TestSigningKey();

  group('catalog', () {
    test('a signed list gives its model with the four files', () {
      final models = ComicTextCatalog.open(_envelope(key, _catalog([_listing()])), key.public);
      expect(models.single.id, 'comic-text');
      expect(models.single.version, 3);
      expect(models.single.license, 'Apache-2.0');
      expect([for (final file in models.single.files) file.name], ComicTextModelListing.fileNames);
      expect(models.single.size, 40);
      expect(ComicTextModelListing.fromJson(models.single.toJson())?.toJson(), models.single.toJson());
    });

    test('a list signed with another key, of another format or a newer schema is refused', () {
      expect(() => ComicTextCatalog.open(_envelope(key, _catalog([_listing()]), signer: TestSigningKey()), key.public), throwsA(ComicTextError.unsigned));
      expect(() => ComicTextCatalog.open(_envelope(key, _catalog([_listing()], format: 'tegnal-censor-models')), key.public), throwsA(ComicTextError.unsigned));
      expect(() => ComicTextCatalog.open(_envelope(key, _catalog([_listing()], schemaVersion: 2)), key.public), throwsA(ComicTextError.unsigned));
      expect(() => ComicTextCatalog.open(utf8.encode('not json'), key.public), throwsA(ComicTextError.unsigned));
    });

    test('a model missing a file, naming one twice, adding another or with an unsafe path is left out', () {
      final models = ComicTextCatalog.open(
        _envelope(key, _catalog([
          _listing(id: 'missing', names: ['detector.onnx', 'ocr-encoder.onnx', 'ocr-decoder.onnx']),
          _listing(id: 'twice', names: ['detector.onnx', 'ocr-encoder.onnx', 'ocr-decoder.onnx', 'ocr-decoder.onnx']),
          _listing(id: 'extra', names: [...ComicTextModelListing.fileNames, 'model.onnx']),
          {..._listing(id: 'climbing'), 'files': [for (final name in ComicTextModelListing.fileNames) {..._file(name), 'path': '../$name'}]},
          _listing(id: 'zero', version: 0),
          // Versions 1 and 2 had older detectors (version 2 without the text mask), which this app no longer reads.
          _listing(id: 'older', version: 1),
          _listing(id: 'unmasked', version: 2),
          _listing(),
        ])),
        key.public,
      );
      expect([for (final model in models) model.id], ['comic-text']);
    });
  });

  group('files', () {
    late Directory root;
    setUp(() => root = Directory.systemTemp.createTempSync('comic-text-test'));
    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    ComicTextModelListing listing({int version = 3}) => ComicTextModelListing.fromJson(_listing(version: version))!;

    Directory download(ComicTextModelFiles files, {List<String> names = ComicTextModelListing.fileNames}) {
      final folder = files.staging();
      for (final name in names) {
        File('${folder.path}/$name').writeAsStringSync(name);
      }
      return folder;
    }

    test('an installed set is found while all its files are there, and a new version replaces it', () {
      final files = ComicTextModelFiles(Directory('${root.path}/ComicTextModels'));
      expect(files.installed(), isNull);
      files.install(download(files), listing());
      expect(files.installed()?.version, 3);
      files.install(download(files), listing(version: 4));
      expect(files.installed()?.version, 4);
      expect(root.listSync(recursive: true).whereType<Directory>().where((folder) => folder.path.contains('staging-')), isEmpty);
      File('${files.current.path}/vocab.txt').deleteSync();
      expect(files.installed(), isNull, reason: 'A set missing a file cannot be read');
    });

    test('a download cut short is cleared by the next one, and removing takes everything', () {
      final files = ComicTextModelFiles(Directory('${root.path}/ComicTextModels'));
      final abandoned = download(files, names: ['detector.onnx']);
      files.install(download(files), listing());
      expect(abandoned.existsSync(), isFalse);
      files.remove();
      expect(files.installed(), isNull);
      expect(files.root.existsSync(), isFalse);
    });

    test('the native reader is given the folder only when the models are here', () {
      final files = ComicTextModelFiles(Directory('${root.path}/ComicTextModels'));
      final store = ComicTextModelStore(files: files, key: key.public);
      expect(store.usable, isNull);
      files.install(download(files), listing(version: 4));
      final installed = ComicTextModelStore(files: files, key: key.public);
      expect(installed.usable, (folder: files.current.path, version: 4));
      installed.offered = listing(version: 5);
      expect(installed.updateAvailable, isTrue);
    });

    // Since 2026-12-06 every page goes to the native reader with the models once they are here: Japanese works are read
    // with Manga OCR, other languages and image mode (no language) block by block; the native side picks the reader.
    test('image translation hands the models over for every language, image mode included', () async {
      const translation = MethodChannel('work.nextline.tegnal/translation');
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(paths, (call) async => root.path);
      messenger.setMockMethodCallHandler(translation, (call) async {
        calls.add(call.arguments as Map<Object?, Object?>);
        return {'regions': <Object?>[]};
      });
      final previous = ComicTextModelStore.shared;
      addTearDown(() {
        messenger.setMockMethodCallHandler(paths, null);
        messenger.setMockMethodCallHandler(translation, null);
        ComicTextModelStore.shared = previous;
      });
      final files = ComicTextModelFiles(Directory('${root.path}/ComicTextModels'));
      ComicTextModelStore.shared = ComicTextModelStore(files: files, key: key.public);
      await ImageTranslation.translate(Uint8List(4), 'ko', language: 'english');
      expect(calls.single.containsKey('comicText'), isFalse, reason: 'Without the models every page keeps the standard text recognition');
      files.install(download(files), listing());
      ComicTextModelStore.shared = ComicTextModelStore(files: files, key: key.public);
      for (final language in ['japanese', 'english', 'korean', null]) {
        calls.clear();
        await ImageTranslation.translate(Uint8List(4), 'ko', language: language);
        expect(calls.single['comicText'], files.current.path, reason: '$language');
        expect(calls.single['comicTextVersion'], 3);
      }
    });
  });

  test('only Japanese works use the models, and AI translation into Japanese does not need them', () {
    expect(ComicTextPreferences.needed('japanese'), isTrue);
    expect(ComicTextPreferences.needed(' Japanese '), isTrue);
    expect(ComicTextPreferences.needed('english'), isFalse);
    expect(ComicTextPreferences.needed(null), isFalse);
    expect(ComicTextPreferences.neededForAI('japanese', 'ko'), isTrue);
    expect(ComicTextPreferences.neededForAI('japanese', 'ja'), isFalse);
    expect(ComicTextPreferences.neededForAI('english', 'ko'), isFalse);
    expect(ComicTextPreferences.status(installed: false), 'Not Downloaded');
    expect(ComicTextPreferences.status(installed: true), 'Downloaded');
  });

  group('settings page', () {
    late Directory root;
    const channel = MethodChannel('work.nextline.tegnal/translation');
    final forgotten = <String>[];

    setUp(() {
      root = Directory.systemTemp.createTempSync('comic-text-page');
      ContentPreferences.defaults = MemoryPreferences();
      forgotten.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        forgotten.add(call.method);
        return null;
      });
    });
    tearDown(() {
      ComicTextModelStore.shared = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    Future<ComicTextModelStore> pump(WidgetTester tester, {required bool installed}) async {
      final files = ComicTextModelFiles(Directory('${root.path}/ComicTextModels'));
      final listing = ComicTextModelListing.fromJson(_listing())!;
      if (installed) {
        final folder = files.staging();
        for (final name in ComicTextModelListing.fileNames) {
          File('${folder.path}/$name').writeAsStringSync(name);
        }
        files.install(folder, listing);
      }
      final store = ComicTextModelStore(files: files, key: key.public)..offered = listing;
      ComicTextModelStore.shared = store;
      tester.view.physicalSize = const Size(1200, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const CupertinoApp(home: ComicTextSettingsView()));
      await tester.pumpAndSettle();
      return store;
    }

    testWidgets('without the models Download Model shows', semanticsEnabled: false, (tester) async {
      await pump(tester, installed: false);
      expect(find.text('Comic Text Recognition'), findsOneWidget);
      expect(find.text('Comic Text Detector + Manga OCR'), findsOneWidget);
      expect(find.text('Apache-2.0'), findsOneWidget);
      expect(find.byKey(const ValueKey('comicText.download')), findsOneWidget);
      expect(find.byKey(const ValueKey('comicText.delete')), findsNothing);
    });

    testWidgets('with the models there is no switch, and Delete asks first', semanticsEnabled: false, (tester) async {
      final store = await pump(tester, installed: true);
      expect(find.byKey(const ValueKey('comicText.download')), findsNothing);
      expect(find.byType(TegnalSwitch), findsNothing);
      await tester.tap(find.byKey(const ValueKey('comicText.delete')));
      await tester.pumpAndSettle();
      expect(find.text('Delete the Comic Text Models?'), findsOneWidget);
      await tester.tap(find.text('Delete').last);
      await tester.pumpAndSettle();
      expect(store.installed, isNull);
      expect(store.files.installed(), isNull);
      expect(forgotten, contains('comicTextForget'));
      expect(find.byKey(const ValueKey('comicText.download')), findsOneWidget);
    });

    testWidgets('the reader prompt offers the download with its size and closes once the models are installed', semanticsEnabled: false, (tester) async {
      final store = await pump(tester, installed: false);
      bool? result;
      await tester.pumpWidget(
        CupertinoApp(
          home: Builder(
            builder: (context) => CupertinoButton(
              onPressed: () async => result = await showComicTextDownloadPrompt(context),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Download the Model for AI Translation'), findsOneWidget);
      expect(find.textContaining('Download ('), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('comicText.prompt.later')));
      await tester.pumpAndSettle();
      expect(result, isFalse);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final folder = store.files.staging();
      for (final name in ComicTextModelListing.fileNames) {
        File('${folder.path}/$name').writeAsStringSync(name);
      }
      store.files.install(folder, store.offered!);
      store.installed = store.files.installed();
      store.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Download the Model for AI Translation'), findsNothing);
      expect(result, isTrue);
    });
  });
}
