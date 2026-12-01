import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/censor/censor_detector.dart';
import 'package:tegnal/core/censor/censor_models.dart';
import 'package:tegnal/core/censor/censor_renderer.dart';
import 'package:tegnal/core/censor/censor_settings.dart';
import 'package:tegnal/core/chat/chat_capabilities.dart';
import 'package:tegnal/core/support/preferences.dart';

CensorModelListing listing(List<String> classes, {int inputSize = 640}) => CensorModelListing(
  id: 'm',
  version: 1,
  title: 'm',
  credit: '',
  source: '',
  license: '',
  inputSize: inputSize,
  classes: classes,
  files: const [CensorModelFile(name: 'model.onnx', path: 'x/model.onnx', size: 1, sha256: '0000000000000000000000000000000000000000000000000000000000000000')],
);

Map<String, Object?> censorInput([Map<String, Object?> fields = const {}]) => {
  'censor': 'same', 'layer': 'all', 'layer_on': 'same', 'mode': 'same', 'effect': 'same', 'area': 'same', 'strength': 'same',
  'margin': 'same', 'words': 'same', 'parts_on': <String>[], 'parts_off': <String>[], 'move': 'same', 'reset': false, ...fields,
};

Future<List<int>> pixels(ui.Image image) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return data!.buffer.asUint8List();
}

Future<ui.Image> solid(int width, int height, Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), Paint()..color = color);
  return recorder.endRecording().toImage(width, height);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('settings', () {
    test('start off with the published layers, a band over the eyes and every part on', () {
      final settings = CensorSettings.load(MemoryPreferences());
      expect(settings.enabled, isFalse);
      expect([for (final layer in settings.layers) layer.modelID], ['deepghs-eye-v1-n', 'booru-yolo-aa22', 'deepghs-censor-v1-n', 'foot-anime-v3']);
      expect([for (final layer in settings.layers) layer.effect], [CensorEffect.band, CensorEffect.mosaic, CensorEffect.mosaic, CensorEffect.mosaic]);
      expect(settings.layers.every((layer) => layer.enabled && layer.mode == CensorMode.cover && layer.disabledParts.isEmpty), isTrue);
    });

    test('save, read back, and clamp what they read, as iOS writes it', () {
      final defaults = MemoryPreferences();
      final layer = const CensorLayer(modelID: 'x', effect: CensorEffect.blur, strength: 0.05, text: 'SECRET', disabledParts: {'chest'});
      CensorSettings(enabled: true, layers: [layer]).save(defaults);
      final read = CensorSettings.load(defaults);
      expect(read.enabled, isTrue);
      expect(read.layers.single, layer);
      defaults.set(CensorSettings.layersKey, jsonEncode([
        {'modelID': 'y', 'strength': 9, 'margin': -1, 'effect': 'sparkles', 'text': 'x' * 60},
      ]));
      final clamped = CensorSettings.load(defaults).layers.single;
      expect(clamped.strength, CensorSettings.strengthRange.max);
      expect(clamped.margin, 0);
      expect(clamped.effect, CensorEffect.mosaic);
      expect(clamped.text.length, CensorSettings.maximumText);
    });

    test('a model without a saved layer takes its default place', () {
      final settings = CensorSettings(layers: [CensorSettings.defaultLayers[2], CensorSettings.defaultLayers[0]]);
      expect([for (final layer in settings.layersFor(['deepghs-eye-v1-n', 'booru-yolo-aa22', 'deepghs-censor-v1-n'])) layer.modelID],
          ['booru-yolo-aa22', 'deepghs-censor-v1-n', 'deepghs-eye-v1-n'], reason: 'Before the first saved layer that comes after it by default, as on iOS');
    });

    test('the signature follows every choice that changes the picture', () {
      const base = CensorLayer(modelID: 'm');
      final signatures = {
        base.signature,
        base.copyWith(effect: CensorEffect.blur).signature,
        base.copyWith(mode: CensorMode.keep).signature,
        base.copyWith(margin: 0.1).signature,
        base.copyWith(text: 'A').signature,
        base.copyWith(disabledParts: {'eyes'}).signature,
        base.copyWith(enabled: false).signature,
      };
      expect(signatures.length, 7);
      expect(base.copyWith(effect: CensorEffect.black, strength: 0.1).signature, base.copyWith(effect: CensorEffect.black).signature, reason: 'Black has no strength');
    });
  });

  group('decoder', () {
    test('a grid keeps the best allowed class per anchor and maps back through the letterbox', () {
      // Two anchors, two classes: anchor 0 is class 1 at 0.9, anchor 1 is below the threshold.
      final output = Float32List.fromList([
        320, 10, // cx
        320, 10, // cy
        64, 4, // w
        32, 4, // h
        0.1, 0.05, // class 0
        0.9, 0.1, // class 1
      ]);
      final finds = CensorDecoder.read(listing(['a', 'b']), output, [1, 6, 2], const Size(1280, 640));
      expect(finds.single.className, 'b');
      // 1280×640 into 640: scale 0.5, the image sits 160 down.
      expect(finds.single.box, const Rect.fromLTRB(576, 288, 704, 352));
      expect(CensorDecoder.read(listing(['a', 'b']), output, [1, 6, 2], const Size(1280, 640), excluding: {'b'}), isEmpty);
    });

    test('end-to-end rows read their class and score', () {
      final output = Float32List.fromList([10, 20, 110, 220, 0.8, 0, 0, 0, 0, 0, 0.1, 0]);
      final finds = CensorDecoder.read(listing(['a']), output, [1, 2, 6], const Size(640, 640));
      expect(finds.single.box, const Rect.fromLTRB(10, 20, 110, 220));
    });

    test('overlapping finds of one class are one find', () {
      final found = CensorDecoder.grid(
        Float32List.fromList([100, 102, 100, 101, 50, 50, 50, 50, 0.9, 0.8]),
        anchors: 2, classes: 1, coefficients: 0, allowed: {0}, threshold: 0.15, overlap: 0.7,
      );
      expect(found.length, 1);
      expect(found.single.score, closeTo(0.9, 1e-6));
    });
  });

  group('renderer', () {
    test('a band joins a pair of eyes and turns along them', () {
      const left = Rect.fromLTWH(100, 200, 40, 20), right = Rect.fromLTWH(180, 220, 40, 20);
      final bands = CensorBand.bands([left, right], widen: 0);
      expect(bands.length, 1);
      expect(bands.single.center, const Offset(160, 220));
      expect(CensorBand.bands([left, right, const Rect.fromLTWH(600, 600, 40, 20)], widen: 0).length, 2);
      expect(CensorBand.bands([left, const Rect.fromLTWH(105, 280, 40, 20)], widen: 0).length, 2, reason: 'Stacked steeply');
    });

    test('black covers the box and nothing else; keep covers everything else', () async {
      final image = await solid(400, 200, const Color(0xFFFFFFFF));
      const find = CensorDetection(className: 'x', score: 0.9, box: Rect.fromLTWH(40, 20, 100, 60));
      final covered = (await CensorRenderer.compose(image, [(const CensorLayer(modelID: 'm', effect: CensorEffect.black, margin: 0), [find])]))!;
      final bytes = await pixels(covered);
      int red(int x, int y) => bytes[(y * 400 + x) * 4];
      expect(red(90, 50), 0);
      expect(red(300, 150), 255);
      final kept = (await CensorRenderer.compose(image, [(const CensorLayer(modelID: 'm', effect: CensorEffect.black, margin: 0, mode: CensorMode.keep), [find])]))!;
      final keptBytes = await pixels(kept);
      expect(keptBytes[(50 * 400 + 90) * 4], 255, reason: 'The find stays');
      expect(keptBytes[(150 * 400 + 300) * 4], 0, reason: 'Everything else is covered');
      expect(await CensorRenderer.compose(image, [(const CensorLayer(modelID: 'm'), <CensorDetection>[])]), isNull, reason: 'Nothing found, nothing drawn');
    });

    test('the band covers the gap between the eyes', () async {
      final image = await solid(400, 300, const Color(0xFFFFFFFF));
      final eyes = [
        const CensorDetection(className: 'eye', score: 0.9, box: Rect.fromLTWH(100, 100, 40, 20)),
        const CensorDetection(className: 'eye', score: 0.9, box: Rect.fromLTWH(220, 100, 40, 20)),
      ];
      final covered = (await CensorRenderer.compose(image, [(const CensorLayer(modelID: 'm', effect: CensorEffect.band, margin: 0), eyes)]))!;
      final bytes = await pixels(covered);
      expect(bytes[(110 * 400 + 180) * 4], 0);
      expect(bytes[(200 * 400 + 180) * 4], 255);
    });
  });

  group('chatbot tool', () {
    test('changes only what it names', () {
      expect(ChatCensor.parse({'censor': 'on'}), isNull);
      expect(ChatCensor.parse(censorInput({'effect': 'sparkles'})), isNull);
      expect(ChatCensor.parse(censorInput({'parts_off': ['elbows']})), isNull);
      const start = CensorSettings();
      expect(ChatCensor.parse(censorInput())!.applied(start, canEnable: true), start);
      final eyes = ChatCensor.parse(censorInput({'censor': 'on', 'layer': 'eyes', 'effect': 'mosaic', 'area': 'circle', 'words': 'SECRET', 'strength': 'higher'}))!;
      final changed = eyes.applied(start, canEnable: true);
      expect(changed.enabled, isTrue);
      final eye = changed.layer('deepghs-eye-v1-n');
      expect((eye.effect, eye.shape, eye.text), (CensorEffect.mosaic, CensorShape.circle, 'SECRET'));
      expect(eye.strength, closeTo(CensorSettings.defaultStrength * 1.5, 1e-9));
      expect(changed.layer('booru-yolo-aa22'), start.layer('booru-yolo-aa22'));
      expect(eyes.applied(start, canEnable: false).enabled, isFalse, reason: 'No model downloaded');
      final parts = ChatCensor.parse(censorInput({'parts_off': ['chest', 'feet'], 'layer': 'feet', 'move': 'top'}))!.applied(start, canEnable: true);
      expect(parts.layer('booru-yolo-aa22').disabledParts, contains('chest'));
      expect(parts.layer('foot-anime-v3').disabledParts, contains('feet'));
      expect(parts.layers.first.modelID, 'foot-anime-v3');
      final text = ChatCensor.describe(parts, layers: [for (final layer in CensorSettings.defaultLayers) layer.modelID], missingModels: false);
      expect(text, startsWith('Censor off. Layers, top first: feet on, cover, mosaic, box'));
      expect(text, contains('Parts off: chest, feet.'));
      expect(ChatCensor.parse(censorInput({'reset': true}))!.applied(parts, canEnable: true).layers, CensorSettings.defaultLayers);
    });

    test('the shared state changes and Undo puts it back', () {
      final state = CensorState(MemoryPreferences());
      final made = ChatCensorTool.apply(censorInput({'layer': 'exposed', 'effect': 'blur'}), state: state)!;
      expect(state.settings.layer('deepghs-censor-v1-n').effect, CensorEffect.blur);
      expect(made.result, contains('exposed on, cover, blur, circle'));
      final undone = ChatCensorTool.undo(made.record, state: state);
      expect(state.settings.layer('deepghs-censor-v1-n').effect, CensorEffect.mosaic);
      expect(undone, startsWith('The person undid this change.'));
      expect(ChatCensorRecord.parse(made.record.toJson())!.layers, made.record.layers);
    });
  });

  test('the signed list opens with the add-on market key and drops bad entries', () {
    expect(() => CensorCatalog.open(utf8.encode('{"payload":"e30=","signature":"MEUCIQ=="}'), CensorModelStore(files: CensorModelFiles(Directory.systemTemp)).key), throwsA(isA<CensorError>()));
  });
}
