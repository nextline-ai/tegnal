import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/censor/censor_detector.dart';
import 'package:tegnal/core/censor/censor_engine.dart';
import 'package:tegnal/core/censor/censor_models.dart';
import 'package:tegnal/core/censor/censor_renderer.dart';
import 'package:tegnal/core/censor/censor_settings.dart';
import 'package:tegnal/core/chat/chat_capabilities.dart';
import 'package:tegnal/core/chat/chat_models.dart';
import 'package:tegnal/core/support/l10n.dart';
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
  'censor': 'same',
  'layer': 'all',
  'layer_on': 'same',
  'mode': 'same',
  'effect': 'same',
  'area': 'same',
  'strength': 'same',
  'margin': 'same',
  'words': 'same',
  'parts_on': <String>[],
  'parts_off': <String>[],
  'move': 'same',
  'reset': false,
  ...fields,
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
    test('start off on the face window: the head stays in a circle, the eyes get the black band', () {
      final settings = CensorSettings.load(MemoryPreferences());
      expect(settings.enabled, isFalse);
      expect(settings.selection, CensorPreset.standardID);
      expect([for (final layer in settings.layers) layer.kind], ['eyes', 'keep']);
      expect([for (final layer in settings.layers) layer.effect], [CensorEffect.band, CensorEffect.mosaic]);
      expect([for (final layer in settings.layers) layer.mode], [CensorMode.cover, CensorMode.keep]);
      expect(settings.layers.last.shape, CensorShape.circle);
      expect(settings.custom, CensorPreset.standard, reason: 'Advanced starts as the window a new censor uses');
    });

    test('presets keep the ids and values iOS has', () {
      expect([for (final preset in CensorPreset.all) preset.id], ['face', 'breasts', 'crotch', 'penis', 'ass', 'armpit', 'feet']);
      expect(CensorPreset.named('face')!.tags, ['ahegao', 'torogao']);
      expect(ChatTags.withPart(['ahegao', 'torogao'], ['sex', 'embarrassed']), ['ahegao', 'sex', 'embarrassed']);
      expect(ChatTags.withPart(['barefoot', 'pantyhose'], ['pantyhose', 'toes']), ['pantyhose', 'toes']);
      List<List<String>> blocks(String id) => [for (final layer in CensorPreset.named(id)!.recipe.layers) layer.blocks];
      expect(blocks('armpit'), [
        ['eyes'],
        ['nipples'],
        ['shoulder'],
      ]);
      expect(blocks('breasts'), [
        ['eyes'],
        ['nipples'],
        ['bareBreasts', 'bareSideBreast', 'nipples'],
      ]);
      expect(blocks('crotch'), [
        ['eyes'],
        ['vulva'],
        ['bareCrotch', 'vulva'],
      ]);
      expect(blocks('ass'), [
        ['eyes'],
        ['vulva', 'penis'],
        ['bareButtocks'],
      ]);
      expect(CensorPreset.named('crotch')!.tags.take(3), ['pussy', 'cum_in_pussy', 'cumdrip']);
      expect(CensorPreset.named('face')!.recipe.layers.first.effect, CensorEffect.band, reason: "the face's eyes get the black band");
      // Round windows: every kept part and every cover on top is a circle; the band draws its own bars.
      for (final preset in CensorPreset.all) {
        for (final layer in preset.recipe.layers) {
          if (layer.effect != CensorEffect.band) expect(layer.shape, CensorShape.circle, reason: layer.id);
        }
        expect(preset.recipe.layers.last.mode, CensorMode.keep, reason: preset.id);
        expect(preset.recipe.layers.first.effect, CensorEffect.band, reason: 'every window bands the eyes on top: ${preset.id}');
        expect(preset.recipe.layers.last.strength, CensorEffect.mosaic.defaultStrength, reason: preset.id);
      }
      expect(CensorPreset.named('feet')!.tags.first, 'barefoot');
      final body = CensorPreset.cover.layers[1];
      expect(body.blocks.first, 'bareBreasts', reason: "The body model's blocks in catalog order");
      expect(body.blocks, containsAll(['chest', 'head', 'catHead', 'wings', 'jackO']));
      expect(body.blocks, isNot(contains('eyes')));
      expect(CensorPreset.cover.layers[2].classNames, {'nipples', 'nipple', 'nipple_f', 'pussy', 'vagina', 'penis'});
    });

    test('save, read back, and clamp what they read, in the shape iOS stores', () {
      final defaults = MemoryPreferences();
      final layer = const CensorLayer(id: 'a', title: 'Mine', blocks: ['chest', 'catHead'], effect: CensorEffect.blur, strength: 0.05, text: 'SECRET');
      final settings = CensorSettings(enabled: true, selection: CensorPreset.customID, custom: CensorRecipe([layer]));
      settings.save(defaults);
      final stored = jsonDecode(defaults.string(CensorSettings.recipesKey)!) as Map;
      expect(stored.keys, unorderedEquals(['selection', 'edits', 'custom', 'version']));
      expect(stored['version'], CensorSettings.presetsVersion);
      expect((stored['custom'] as Map)['layers'], [
        {
          'id': 'a', 'title': 'Mine', 'blocks': ['chest', 'catHead'], 'enabled': true, 'mode': 'cover', 'effect': 'blur', 'shape': 'box', //
          'strength': 0.05, 'margin': 0.03, 'text': 'SECRET', 'textSize': 0.035,
        },
      ]);
      expect(CensorSettings.load(defaults), settings);
      defaults.set(
        CensorSettings.recipesKey,
        jsonEncode({
          'selection': 'sparkles',
          'edits': {
            'nothing': {'layers': []},
          },
          'custom': {
            'layers': [
              {
                'blocks': ['eyes'],
                'strength': 9,
                'margin': -1,
                'effect': 'sparkles',
                'text': 'x' * 60,
              },
            ],
          },
        }),
      );
      final read = CensorSettings.load(defaults);
      expect(read.selection, CensorPreset.standardID, reason: 'An unknown preset reads as the standard one');
      expect(read.edits, isEmpty);
      final clamped = read.custom.layers.single;
      expect(clamped.strength, CensorSettings.strengthRange.max);
      expect(clamped.margin, 0);
      expect(clamped.effect, CensorEffect.mosaic);
      expect(clamped.text.length, CensorSettings.maximumText);
      expect(clamped.id, isNotEmpty);
    });

    test('a preset changed on its page keeps the change apart and goes back when put back', () {
      final start = CensorSettings();
      final armpit = CensorPreset.named('armpit')!.recipe;
      final changed = start.withRecipe(CensorRecipe([...armpit.layers.take(2), armpit.layers.last.copyWith(effect: CensorEffect.black)]), 'armpit');
      expect(changed.isEdited('armpit'), isTrue);
      expect(changed.recipeFor('armpit').layers.last.effect, CensorEffect.black);
      expect(changed.recipe, start.recipe, reason: 'The face window is still the one in use');
      expect(changed.withRecipe(armpit, 'armpit').isEdited('armpit'), isFalse);
      final layers = changed.copyWith(selection: 'armpit').withLayers([armpit.layers.last.copyWith(margin: 0.1)]);
      expect(layers.recipeFor('armpit').layers.single.margin, 0.1, reason: 'The layers in use belong to the chosen preset');
      expect(CensorSettings.fromJson(layers.toJson()), layers);
    });

    test('renamed windows and changes to old windows are read into the new ones', () {
      final defaults = MemoryPreferences();
      // A build before round windows saved the pussy window with a change to the face; no version.
      final face = {
        'layers': [
          {
            'id': 'face.eyes',
            'blocks': ['eyes'],
            'effect': 'mosaic',
            'shape': 'circle',
          },
          {
            'id': 'face.keep',
            'blocks': ['head'],
            'mode': 'keep',
          },
        ],
      };
      defaults.set(
        CensorSettings.recipesKey,
        jsonEncode({
          'selection': 'pussy',
          'edits': {'face': face},
          'custom': face,
        }),
      );
      final read = CensorSettings.load(defaults);
      expect(read.selection, 'crotch');
      expect(read.edits, isEmpty, reason: 'the old face change would hide the new eye band');
      expect(read.recipeFor('face'), CensorPreset.named('face')!.recipe);
      // What this build saves keeps its changes.
      final changed = read.copyWith(selection: 'feet');
      final edited = changed.withLayers([changed.layers.first.copyWith(margin: 0.2), ...changed.layers.skip(1)]);
      edited.save(defaults);
      expect(CensorSettings.load(defaults), edited);
      expect(
        ChatCensorPreset.parse({'preset': 'pussy', 'effect': 'same', 'strength': 'same', 'margin': 'same', 'words': 'same'})!.applied(read, canEnable: true).selection,
        'crotch',
      );
    });

    group('old per-model layers', () {
      CensorSettings adopt(List<Map<String, Object?>> layers) {
        final defaults = MemoryPreferences({CensorSettings.enabledKey: true, CensorSettings.legacyLayersKey: jsonEncode(layers)});
        return CensorSettings.load(defaults);
      }

      test('never changed become the standard preset', () {
        final settings = adopt([
          {'modelID': 'deepghs-eye-v1-n', 'effect': 'band', 'shape': 'box', 'margin': 0.01},
          {'modelID': 'booru-yolo-aa22', 'margin': 0.02},
          {'modelID': 'deepghs-censor-v1-n', 'shape': 'circle', 'margin': 0.03},
          {'modelID': 'foot-anime-v3', 'margin': 0.02},
        ]);
        expect(settings.enabled, isTrue);
        expect(settings.selection, CensorPreset.standardID);
        expect(settings.edits, isEmpty);
      });

      test('changed ones become Advanced, parts switched off left out, missing models in their standard place', () {
        final settings = adopt([
          {
            'modelID': 'deepghs-censor-v1-n',
            'effect': 'blur',
            'shape': 'circle',
            'strength': 0.5,
            'disabledParts': ['penis'],
          },
          {'modelID': 'deepghs-eye-v1-n', 'enabled': false, 'text': 'HIDDEN'},
          {'modelID': 'someone-elses-model'},
        ]);
        expect(settings.selection, CensorPreset.customID);
        final layers = settings.custom.layers;
        expect(
          [for (final layer in layers) layer.kind],
          ['body', 'exposed', 'eyes', 'feet'],
          reason: 'As iOS: a missing layer goes before the first saved one that comes after it in the standard preset',
        );
        expect(layers[1].blocks, ['nipples', 'vulva']);
        expect((layers[1].effect, layers[1].strength), (CensorEffect.blur, CensorSettings.strengthRange.max));
        expect((layers[2].enabled, layers[2].text, layers[2].effect), (false, 'HIDDEN', CensorEffect.band), reason: "Unsaved values keep the standard layer's");
        expect(layers[0].blocks, CensorPreset.cover.layers[1].blocks);
        expect(layers.map((layer) => layer.id).toSet().length, 4);
      });

      test('the new form wins once saved', () {
        final defaults = MemoryPreferences({
          CensorSettings.legacyLayersKey: jsonEncode([
            {'modelID': 'deepghs-eye-v1-n', 'effect': 'black'},
          ]),
        });
        final adopted = CensorSettings.load(defaults);
        expect(adopted.selection, CensorPreset.customID);
        adopted.copyWith(selection: 'feet').save(defaults);
        expect(CensorSettings.load(defaults).selection, 'feet');
      });
    });

    test('a layer is named by its own name, its kind or its blocks', () {
      expect(const CensorLayer(id: 'a', blocks: ['eyes'], title: '  Mine ').displayTitle, 'Mine');
      expect(const CensorLayer(id: 'a', kind: 'feet', blocks: ['eyes']).displayTitle, L10n.text('censor.layer.feet'));
      expect(const CensorLayer(id: 'a', blocks: []).displayTitle, isNotEmpty);
    });

    test('the signature follows every choice that changes the picture, not the id or name', () {
      const base = CensorLayer(id: 'm', blocks: ['eyes']);
      final signatures = {
        base.signature,
        base.copyWith(effect: CensorEffect.blur).signature,
        base.copyWith(mode: CensorMode.keep).signature,
        base.copyWith(margin: 0.1).signature,
        base.copyWith(text: 'A').signature,
        base.copyWith(blocks: ['eyes', 'feet']).signature,
        base.copyWith(enabled: false).signature,
      };
      expect(signatures.length, 7);
      expect(
        base.copyWith(effect: CensorEffect.black, strength: 0.1).signature,
        base.copyWith(effect: CensorEffect.black).signature,
        reason: 'Black has no strength',
      );
      expect(base.copyWith(id: 'other', title: 'Named').signature, base.signature);
      expect(base.copyWith(blocks: []).signature, 'off');
    });
  });

  group('engine', () {
    test('finds go to the layers whose blocks name their class', () {
      const eye = CensorDetection(className: 'eye', score: 0.9, box: Rect.fromLTWH(0, 0, 10, 10));
      const nipple = CensorDetection(className: 'nipple_f', score: 0.9, box: Rect.fromLTWH(20, 20, 10, 10));
      const cat = CensorDetection(className: 'hcat', score: 0.9, box: Rect.fromLTWH(40, 40, 10, 10));
      const layers = [
        CensorLayer(id: 'a', blocks: ['eyes', 'catHead']),
        CensorLayer(id: 'b', blocks: ['nipples']),
        CensorLayer(id: 'c', blocks: ['nipples'], enabled: false),
        CensorLayer(id: 'd', blocks: []),
      ];
      final assigned = CensorEngine.assign([eye, nipple, cat], layers);
      expect([for (final (layer, _) in assigned) layer.id], ['a', 'b'], reason: 'Switched-off and empty layers draw nothing');
      expect(assigned[0].$2, [eye, cat]);
      expect(assigned[1].$2, [nipple]);
    });
  });

  group('window skip', () {
    test('a window tells whether its kept part was found, and keepsParts names the settings that have one', () {
      CensorDetection find(String name) => CensorDetection(className: name, score: 0.9, box: const Rect.fromLTWH(0, 0, 10, 10));
      final cover = CensorLayer(id: 'band', blocks: ['eyes']);
      final keep = CensorLayer(id: 'keep', blocks: ['penis'], mode: CensorMode.keep);
      expect(CensorEngine.keptFound(CensorEngine.assign([find('eye')], [cover])), isNull, reason: 'No window, nothing to tell');
      expect(CensorEngine.keptFound(CensorEngine.assign([find('eye')], [cover, keep])), isFalse, reason: 'Only the eyes: nothing shows');
      expect(CensorEngine.keptFound(CensorEngine.assign([find(keep.classNames.first)], [cover, keep])), isTrue);
      expect(CensorSettings(selection: 'feet').keepsParts, isFalse, reason: 'Off');
      expect(CensorSettings(enabled: true, selection: 'feet').keepsParts, isTrue, reason: 'Every window keeps a part');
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
        anchors: 2,
        classes: 1,
        coefficients: 0,
        allowed: {0},
        threshold: 0.15,
        overlap: 0.7,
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
      final covered = (await CensorRenderer.compose(image, [
        (const CensorLayer(id: 'm', blocks: ['eyes'], effect: CensorEffect.black, margin: 0), [find]),
      ]))!;
      final bytes = await pixels(covered);
      int red(int x, int y) => bytes[(y * 400 + x) * 4];
      expect(red(90, 50), 0);
      expect(red(300, 150), 255);
      final kept = (await CensorRenderer.compose(image, [
        (const CensorLayer(id: 'm', blocks: ['eyes'], effect: CensorEffect.black, margin: 0, mode: CensorMode.keep), [find]),
      ]))!;
      final keptBytes = await pixels(kept);
      expect(keptBytes[(50 * 400 + 90) * 4], 255, reason: 'The find stays');
      expect(keptBytes[(150 * 400 + 300) * 4], 0, reason: 'Everything else is covered');
      expect(
        await CensorRenderer.compose(image, [
          (const CensorLayer(id: 'm', blocks: ['eyes']), <CensorDetection>[]),
        ]),
        isNull,
        reason: 'Nothing found, nothing drawn',
      );
    });

    test('the band covers the gap between the eyes', () async {
      final image = await solid(400, 300, const Color(0xFFFFFFFF));
      final eyes = [
        const CensorDetection(className: 'eye', score: 0.9, box: Rect.fromLTWH(100, 100, 40, 20)),
        const CensorDetection(className: 'eye', score: 0.9, box: Rect.fromLTWH(220, 100, 40, 20)),
      ];
      final covered = (await CensorRenderer.compose(image, [
        (const CensorLayer(id: 'm', blocks: ['eyes'], effect: CensorEffect.band, margin: 0), eyes),
      ]))!;
      final bytes = await pixels(covered);
      expect(bytes[(110 * 400 + 180) * 4], 0);
      expect(bytes[(200 * 400 + 180) * 4], 255);
    });
  });

  group('chatbot tool', () {
    CensorLayer kind(CensorSettings settings, String kind) => settings.layers.firstWhere((layer) => layer.kind == kind);

    test('changes only what it names, in the recipe in use', () {
      expect(ChatCensor.parse({'censor': 'on'}), isNull);
      expect(ChatCensor.parse(censorInput({'effect': 'sparkles'})), isNull);
      expect(
        ChatCensor.parse(
          censorInput({
            'parts_off': ['elbows'],
          }),
        ),
        isNull,
      );
      final start = CensorSettings();
      expect(ChatCensor.parse(censorInput())!.applied(start, canEnable: true), start);
      final eyes = ChatCensor.parse(
        censorInput({'censor': 'on', 'layer': 'eyes', 'effect': 'mosaic', 'area': 'circle', 'words': 'SECRET', 'strength': 'higher'}),
      )!;
      final changed = eyes.applied(start, canEnable: true);
      expect(changed.enabled, isTrue);
      expect(changed.isEdited(CensorPreset.standardID), isTrue, reason: 'The standard preset in use is changed on its own');
      final eye = kind(changed, 'eyes');
      expect((eye.effect, eye.shape, eye.text), (CensorEffect.mosaic, CensorShape.circle, 'SECRET'));
      expect(eye.strength, closeTo(CensorSettings.defaultStrength * 1.5, 1e-9));
      expect(eyes.applied(start, canEnable: false).enabled, isFalse, reason: 'No model downloaded');
      final banded = CensorSettings(selection: CensorPreset.customID, custom: CensorPreset.cover);
      final band = ChatCensor.parse(censorInput({'layer': 'eyes', 'area': 'box'}))!.applied(banded, canEnable: true);
      expect(kind(band, 'eyes').effect, CensorEffect.black, reason: 'An area of its own leaves the band');
    });

    test('parts off leave every layer; parts on go back to their standard layer', () {
      final start = CensorSettings().withRecipe(CensorPreset.cover, CensorPreset.standardID);
      final off = ChatCensor.parse(
        censorInput({
          'parts_off': ['chest', 'feet'],
          'layer': 'feet',
          'move': 'top',
        }),
      )!.applied(start, canEnable: true);
      expect(kind(off, 'body').blocks, isNot(contains('chest')));
      expect(kind(off, 'feet').blocks, isEmpty);
      expect(off.layers.first.kind, 'feet');
      final text = ChatCensor.describe(off, missingModels: false);
      expect(text, startsWith('Censor off. Preset face (changed). Layers, top first: feet on, cover, mosaic, box'));
      expect(text, contains('Parts in no layer: chest, feet.'));
      final on = ChatCensor.parse(
        censorInput({
          'parts_on': ['chest'],
        }),
      )!.applied(off, canEnable: true);
      expect(kind(on, 'body').blocks.last, 'chest');
      final covering = CensorSettings(selection: CensorPreset.customID, custom: CensorRecipe([CensorPreset.cover.layers[2]]));
      final eyesOn = ChatCensor.parse(
        censorInput({
          'parts_on': ['eyes'],
        }),
      )!.applied(covering, canEnable: true);
      expect(eyesOn.layers.single.blocks, contains('eyes'), reason: 'No eyes layer: the first covering layer takes it');
      expect(ChatCensor.parse(censorInput({'reset': true}))!.applied(off, canEnable: true).isEdited(CensorPreset.standardID), isFalse);
    });

    test('keep never covers the whole image, and the result names parts in no layer, as iOS', () {
      final changed = ChatCensor.parse(
        censorInput({
          'parts_off': ['chest', 'legs_apart'],
          'layer': 'body',
          'mode': 'keep',
          'area': 'whole',
          'move': 'top',
        }),
      )!.applied(CensorSettings().withRecipe(CensorPreset.cover, CensorPreset.standardID), canEnable: true);
      final body = kind(changed, 'body');
      expect(body.blocks.toSet().intersection({'chest', 'legsApart', 'standingSplitBare'}), isEmpty);
      expect((body.mode, body.shape), (CensorMode.keep, CensorShape.box));
      final text = ChatCensor.describe(changed, missingModels: false);
      expect(text, startsWith('Censor off. Preset face (changed). Layers, top first: body on, keep, mosaic, box'));
      expect(text, endsWith('Parts in no layer: chest, legs_apart.'));
      expect(text.length, lessThanOrEqualTo(ChatWireRequest.maximumResultText));
    });

    test('a layer the preset lacks comes from the standard one, in its place', () {
      final penis = CensorSettings(selection: 'penis');
      final made = ChatCensor.parse(censorInput({'layer': 'exposed', 'effect': 'black'}))!.applied(penis, canEnable: true);
      expect([for (final layer in made.layers) layer.kind], ['eyes', 'exposed', 'keep']);
      expect(made.layers[1].effect, CensorEffect.black);
      final reset = ChatCensor.parse(censorInput({'layer': 'exposed', 'reset': true}))!.applied(made, canEnable: true);
      expect(reset.layers[1].effect, CensorPreset.cover.layers[2].effect);
      expect(reset.layers.last, CensorPreset.named('penis')!.recipe.layers.last);
      expect(ChatCensor.layerName(const CensorLayer(id: 'x', blocks: ['catHead', 'foxHead', 'wings'])), 'animal_heads+wings');
    });

    test('censor_preset picks a preset and changes all its layers', () {
      expect(ChatCensorPreset.parse({'preset': 'feet'}), isNull);
      expect(ChatCensorPreset.parse({'preset': 'loud', 'effect': 'same', 'strength': 'same', 'margin': 'same', 'words': 'same'}), isNull);
      expect(ChatCensorPreset.parse({'preset': 'feet', 'effect': 'band', 'strength': 'same', 'margin': 'same', 'words': 'same'}), isNull, reason: 'No band for every layer');
      final start = CensorSettings();
      final feet = ChatCensorPreset.parse({'preset': 'feet', 'effect': 'blur', 'strength': 'lower', 'margin': 'same', 'words': 'NO'})!.applied(start, canEnable: true);
      expect((feet.enabled, feet.selection), (true, 'feet'));
      expect([for (final layer in feet.layers) layer.effect], [CensorEffect.band, CensorEffect.blur]);
      expect(feet.layers.last.strength, closeTo(CensorEffect.blur.defaultStrength / 1.5, 1e-9), reason: 'a switch to blur starts at 2%');
      expect([for (final layer in feet.layers) layer.text], ['NO', ''], reason: 'words go on the eye band');
      expect(start.isEdited('feet'), isFalse);
      final cover = CensorSettings(selection: CensorPreset.customID, custom: CensorPreset.cover);
      final broad = ChatCensorPreset.parse({'preset': 'custom', 'effect': 'mosaic', 'strength': 'same', 'margin': 'same', 'words': 'NO'})!.applied(cover, canEnable: true);
      expect(
        [for (final layer in broad.layers) layer.effect],
        [CensorEffect.band, CensorEffect.mosaic, CensorEffect.mosaic, CensorEffect.mosaic],
        reason: 'A band is left alone when every layer is changed',
      );
      expect(
        ChatCensorPreset.parse({'preset': 'face', 'effect': 'same', 'strength': 'same', 'margin': 'same', 'words': 'same'})!.applied(start, canEnable: false).enabled,
        isFalse,
      );
      final off = ChatCensorPreset.parse({'preset': 'off', 'effect': 'same', 'strength': 'same', 'margin': 'same', 'words': 'same'})!.applied(feet, canEnable: true);
      expect((off.enabled, off.selection), (false, 'feet'));
      expect(
        ChatCensorPreset.state(feet, missingModels: false),
        'Image censor on, preset feet (changed), part tags barefoot, pantyhose, soles, toes, footjob, effects band/blur, strength 1%, margin 5%, words "NO".',
      );
      expect(
        ChatCensorPreset.state(start, missingModels: true),
        'Image censor off, preset face, part tags ahegao, torogao, effects band/mosaic, strength 3%, margin 4%. Models not downloaded, so it cannot be on yet; the card offers the download.',
      );
    });

    test('the preset tool writes on the band and widens only the kept part', () {
      Map<String, Object?> input(String preset, {String margin = 'same', String words = 'same'}) => {
        'preset': preset,
        'effect': 'mosaic',
        'strength': 'same',
        'margin': margin,
        'words': words,
      };
      final face = ChatCensorPreset.parse(input('face', words: '허접'))!.applied(CensorSettings(), canEnable: true);
      expect([for (final layer in face.layers) layer.effect], [CensorEffect.band, CensorEffect.mosaic]);
      expect([for (final layer in face.layers) layer.text], ['허접', ''], reason: 'words go on the eye band');
      final breasts = ChatCensorPreset.parse(input('breasts', margin: 'smaller', words: 'NO'))!.applied(CensorSettings(), canEnable: true);
      final original = CensorPreset.named('breasts')!.recipe.layers;
      expect(breasts.layers[1].margin, original[1].margin, reason: 'the nipple cover keeps its size');
      expect(breasts.layers[2].margin, closeTo(original[2].margin - 0.02, 0.0001));
      expect([for (final layer in breasts.layers) layer.text], ['NO', '', ''], reason: 'words go on the eye band');
      final custom = CensorSettings(
        selection: CensorPreset.customID,
        custom: CensorRecipe([CensorLayer.make(blocks: const ['feet'])]),
      );
      final plain = ChatCensorPreset.parse(input('custom', words: 'NO'))!.applied(custom, canEnable: true);
      expect([for (final layer in plain.layers) layer.text], ['NO'], reason: 'without a band, words go over what is covered');
    });

    test('the shared state changes and Undo puts it back', () {
      final state = CensorState(MemoryPreferences());
      final made = ChatCensorTool.apply('censor', censorInput({'layer': 'eyes', 'effect': 'blur'}), state: state)!;
      expect(kind(state.settings, 'eyes').effect, CensorEffect.blur);
      expect(made.result, contains('eyes on, cover, blur, box'));
      final record = ChatCensorRecord.parse(jsonDecode(jsonEncode(made.record.toJson())))!;
      expect(record.before, made.record.before);
      final undone = ChatCensorTool.undo(record, state: state);
      expect(kind(state.settings, 'eyes').effect, CensorEffect.band);
      expect(undone, startsWith('The person undid this change. Image censor off, preset face'));
      final preset = ChatCensorTool.apply('censor_preset', {'preset': 'feet', 'effect': 'same', 'strength': 'same', 'margin': 'same', 'words': 'same'}, state: state)!;
      expect(state.settings.selection, 'feet');
      expect(preset.result, startsWith('Image censor off, preset feet'), reason: 'No model downloaded, so it stays off');
      expect(preset.record.needsModels, isTrue);
      expect(ChatCensorTool.apply('censor_preset', censorInput(), state: state), isNull);
      expect(ChatCensorTool.state(state: state), startsWith('Image censor off, preset feet'));
    });

    test('a character holds the censor: the person cannot change it, she still can, and the line says so', () {
      final defaults = MemoryPreferences();
      final state = CensorState(defaults);
      ChatCensorTool.hold(state: state, canEnable: true);
      expect(state.locked, isTrue);
      expect(state.settings.enabled, isTrue, reason: 'A task turns the censor on when a model is here');
      final held = state.settings;
      state.edit(held.copyWith(enabled: false, selection: 'feet'));
      expect(state.settings, held, reason: 'The person\'s edit is refused while held');
      final preset = ChatCensorTool.apply('censor_preset', {'preset': 'feet', 'effect': 'same', 'strength': 'same', 'margin': 'same', 'words': 'same'}, state: state)!;
      expect(state.settings.selection, 'feet', reason: 'Her own tools still change it');
      expect(preset.result, contains('preset feet, locked'), reason: 'The hold is named just after the preset');
      expect(ChatCensorTool.undo(preset.record, state: state), startsWith('The censor is locked, so this was not undone.'));
      expect(state.settings.selection, 'feet');
      expect(CensorState(defaults).locked, isTrue, reason: 'The hold is kept across launches');

      state.releaseByPerson();
      expect(state.locked, isFalse);
      expect(ChatCensorTool.state(state: state), contains('the person unlocked it'));
      final lock = ChatCensorTool.apply('censor_lock', {'lock': 'on'}, state: state)!;
      expect(state.locked, isTrue);
      expect(state.broken, isFalse, reason: 'Locking again forgets the broken hold');
      expect(lock.record.before, isNull, reason: 'A lock has no Undo');
      ChatCensorTool.apply('censor_lock', {'lock': 'same'}, state: state);
      expect(state.locked, isTrue);
      ChatCensorTool.apply('censor_lock', {'lock': 'off'}, state: state);
      expect(state.locked, isFalse);
      expect(ChatCensorTool.apply('censor_lock', {'lock': 'maybe'}, state: state), isNull);

      final off = CensorState(MemoryPreferences());
      ChatCensorTool.hold(state: off, canEnable: false);
      expect(off.locked, isTrue);
      expect(off.settings.enabled, isFalse, reason: 'Without a model it cannot turn on');
    });

    test('records an older build kept read without Undo', () {
      final old = ChatCensorRecord.parse({
        'enabled': true,
        'layers': [
          {'modelID': 'deepghs-eye-v1-n'},
        ],
        'needsModels': false,
        'undone': false,
      })!;
      expect(old.before, isNull);
    });
  });

  test('the signed list opens with the add-on market key and drops bad entries', () {
    expect(
      () => CensorCatalog.open(utf8.encode('{"payload":"e30=","signature":"MEUCIQ=="}'), CensorModelStore(files: CensorModelFiles(Directory.systemTemp)).key),
      throwsA(isA<CensorError>()),
    );
  });
}
