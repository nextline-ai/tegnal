// Ported from native-ios/TEGNALTests/SettingsCatalogTests.swift (`SettingsAssistantOnDeviceTests`): the on-device engine
// beside Claude — the automatic fallback per kind of failure, Use On-Device AI Only, the caption, ⓘ's switch gated on
// the model's status, and Gemini Nano's prompt and answer. The engine is a stub: no model runs here.

import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tegnal/core/chat/chat_client.dart';
import 'package:tegnal/core/chat/chat_models.dart';
import 'package:tegnal/core/content/content_environment.dart';
import 'package:tegnal/core/content/manga_urls.dart' show ContentPreferences;
import 'package:tegnal/core/support/l10n.dart';
import 'package:tegnal/core/support/preferences.dart';
import 'package:tegnal/core/sync/library_sync_adapter.dart' show LibrarySyncAdapter;
import 'package:tegnal/presentation/content/image_translation.dart' show AITranslationModel;
import 'package:tegnal/presentation/content/reader_models.dart';
import 'package:tegnal/presentation/settings/settings_assistant.dart';
import 'package:tegnal/presentation/settings/settings_assistant_card.dart';
import 'package:tegnal/presentation/settings/settings_home.dart';
import 'package:tegnal/presentation/settings/settings_on_device.dart';

/// An engine that turns right to left on, and counts what it was asked.
class _Engine {
  bool available = true;
  Object? failure;
  final asked = <(String request, int history)>[];

  SettingsOnDeviceEngine get engine => SettingsOnDeviceEngine(
    name: 'Gemini Nano',
    isAvailable: () async => available,
    answer: (request, items, env, history) async {
      asked.add((request, history.length));
      expect(items.any((item) => item.id == 'reader.rtl'), isTrue);
      if (failure case final failure?) throw failure;
      return SettingsOnDevicePlan(changes: [('reader.rtl', 'on')], reply: 'ignored').answer;
    },
  );
}

void main() {
  late Preferences defaults;

  void useLanguage(String language) {
    L10n.language = language;
    L10n.table = Map<String, String>.from(jsonDecode(File('assets/l10n/$language.json').readAsStringSync()) as Map);
  }

  setUp(() {
    useLanguage('en');
    defaults = MemoryPreferences();
    ContentPreferences.defaults = defaults;
    ReaderPreferences.booruDefaults = MemoryPreferences();
  });

  tearDown(() {
    L10n.table = const {};
    L10n.language = 'en';
  });

  SettingsEnvironment environment() => SettingsEnvironment(content: ContentEnvironment(browserPreferences: defaults));

  test('every kind of Claude failure falls back on device and says why', () async {
    final failures = <(ChatError, String)>[
      (ChatError.offline, 'assistant.reason.offline'),
      (ChatError.credits, 'assistant.reason.credits'),
      (ChatError.budget, 'assistant.reason.budget'),
      (ChatError.closed, 'assistant.reason.off'),
      (ChatError.off, 'assistant.reason.off'),
      (ChatError.upstream, 'assistant.reason.server'),
      (ChatError.server(500), 'assistant.reason.server'),
      (ChatError.token, 'assistant.reason.signIn'),
      (ChatError.rate, 'assistant.reason.busy'),
      (ChatError.request, 'assistant.reason.server'),
    ];
    for (final (failure, reason) in failures) {
      defaults.remove('reader.rtl');
      final engine = _Engine();
      var sent = 0;
      final assistant = SettingsAssistant(
        send: (_) async {
          sent++;
          throw failure;
        },
        onDevice: engine.engine,
        onDeviceOnly: () => false,
      );
      await assistant.ask('read right to left', env: environment(), booru: false);
      final turn = assistant.turns.last;
      expect(sent, 1, reason: 'Claude is asked first');
      expect(engine.asked, hasLength(1), reason: '$failure');
      expect(turn.failed, isFalse, reason: '$failure');
      expect(turn.changes.map((change) => change.itemID), ['reader.rtl']);
      expect(defaults.boolean('reader.rtl'), isTrue);
      expect(turn.reply, L10n.text('Changed %@.', [L10n.text('Read Right to Left')]), reason: 'the reply names the change exactly');
      expect(turn.onDevice, 'Gemini Nano');
      expect(SettingsAssistant.caption(turn), L10n.text('assistant.onDevice.fallback', ['Gemini Nano', L10n.text(reason)]), reason: '$failure');
      expect(turn.answered, isTrue, reason: 'an on-device answer goes back as history like Claude\'s');
    }
  });

  test('a refusal is not a failure, and Claude\'s answer has no caption', () async {
    final engine = _Engine();
    final answers = [
      const ChatAssistAnswer(text: '', stop: 'refusal', cost: 0),
      ChatAssistAnswer(text: 'It\'s on the Viewer page.', tools: [ChatAssistTool.opening('viewer')]),
    ];
    final assistant = SettingsAssistant(send: (_) async => answers.removeAt(0), onDevice: engine.engine, onDeviceOnly: () => false);
    await assistant.ask('something odd', env: environment(), booru: false);
    expect(assistant.turns.last.reply, L10n.text('assistant.error.refused'));
    await assistant.ask('where is reading direction?', env: environment(), booru: false);
    expect(engine.asked, isEmpty);
    expect(SettingsAssistant.caption(assistant.turns.last), isNull);
  });

  test('Use On-Device AI Only never calls the server', () async {
    final engine = _Engine();
    var sent = 0;
    final assistant = SettingsAssistant(
      send: (_) async {
        sent++;
        return const ChatAssistAnswer(text: 'no');
      },
      onDevice: engine.engine,
      onDeviceOnly: () => true,
    );
    await assistant.ask('read right to left', env: environment(), booru: false);
    await assistant.ask('and again', env: environment(), booru: false);
    expect(sent, 0);
    expect(engine.asked.map((ask) => ask.$2), [0, 1], reason: 'earlier on-device answers go to the next request');
    expect(SettingsAssistant.caption(assistant.turns.first), L10n.text('assistant.onDevice.answered', ['Gemini Nano']));

    engine.available = false;
    await assistant.ask('one more', env: environment(), booru: false);
    expect(sent, 0, reason: 'still never the server, even when the device cannot answer');
    expect(assistant.turns.last.reply, L10n.text('assistant.onDevice.unavailable'));
    expect(assistant.turns.last.failed, isTrue);

    engine
      ..available = true
      ..failure = const FormatException('no JSON');
    await assistant.ask('fails', env: environment(), booru: false);
    expect(assistant.turns.last.reply, L10n.text('assistant.onDevice.unavailable'));
    expect(sent, 0);
  });

  test('without an on-device model the error stays; when both fail, Claude\'s error shows', () async {
    final engine = _Engine()..available = false;
    final assistant = SettingsAssistant(send: (_) async => throw ChatError.offline, onDevice: engine.engine, onDeviceOnly: () => false);
    expect(await assistant.availableOnDevice(), isNull);
    await assistant.ask('read right to left', env: environment(), booru: false);
    expect(assistant.turns.last.reply, L10n.text('chat.error.offline'));
    expect(engine.asked, isEmpty);
    engine.available = true;
    expect((await assistant.availableOnDevice())?.name, 'Gemini Nano');
    expect(await SettingsAssistant(onDevice: null).availableOnDevice(), isNull);

    engine.failure = const FormatException('no JSON');
    final both = SettingsAssistant(send: (_) async => throw ChatError.credits, onDevice: engine.engine, onDeviceOnly: () => false);
    await both.ask('read right to left', env: environment(), booru: false);
    expect(both.turns.last.outOfCredits, isTrue);
    expect(both.turns.last.onDevice, isNull);
  });

  test('the switch is kept on this device, off by default, never synced', () {
    expect(SettingsOnDeviceOnly.value, isFalse);
    SettingsOnDeviceOnly.value = true;
    expect(SettingsAssistant().onDeviceOnly(), isTrue);
    expect(LibrarySyncAdapter.commonPreferences, isNot(contains(SettingsOnDeviceOnly.key)));
    expect(GeminiNanoAssistant.engine, isNull, reason: 'no device model in widget tests');
  });

  test('Gemini Nano\'s plan becomes Claude\'s tools, keeps the request\'s tags and reads loose JSON', () {
    final changing = SettingsOnDevicePlan(changes: [('reader.rtl', 'on')], reply: 'words', open: 'viewer').answer;
    expect(changing.tools.single.name, ChatAssistTool.change, reason: 'a page only when nothing changes');
    expect(changing.text, '');
    expect(changing.cost, 0);
    final opening = SettingsOnDevicePlan(reply: 'It is on the Viewer page.', open: 'viewer').answer;
    expect(opening.tools.single.page, 'viewer');
    expect(opening.text, 'It is on the Viewer page.');

    final items = SettingsCatalog.items(booru: false);
    expect(SettingsOnDeviceText.requestTags('Hide “artist:some_one” and big_breasts, please.'), ['artist:some_one', 'big_breasts']);
    final masked = SettingsOnDeviceText.maskingTags('Hide male:males_only and big_breasts, then show male:males_only');
    expect(masked.request, 'Hide TAG1 and TAG2, then show TAG1');
    final plan = SettingsOnDeviceText.unmaskingTags(
      masked.tags,
      SettingsOnDevicePlan(changes: [('search.hideTags', 'TAG2'), ('reader.rtl', 'on')], reply: 'Hid TAG2.'),
      items,
    );
    expect(plan.reply, 'Hid big_breasts.');
    expect(plan.changes.map((change) => change.$2), ['big_breasts', 'on']);

    final parsed = SettingsOnDeviceText.parse(
      'Sure! ```json\n{"changes": [{"id": "reader.rtl", "value": true}, {"id": "reader.dimming", "value": 30}, {"id": "reader.rtl", "value": "off"}], "open": null, "reply": "Set reader.rtl."}\n```',
      items,
    );
    expect(parsed.changes, [('reader.rtl', 'on'), ('reader.dimming', '30')], reason: 'booleans and numbers as the controls take them; a setting once');
    expect(parsed.open, isNull);
    expect(parsed.reply, 'Set ${L10n.text('Read Right to Left')}.', reason: 'ids in the reply become names on screen');
    expect(() => SettingsOnDeviceText.parse('no json here', items), throwsFormatException);
  });

  test('the small model\'s prompt lists only changeable settings, never the tags, and fits Gemini Nano', () {
    final env = environment();
    env.content.defaultExcludedTags = 'secret:one secret:two';
    final controlled = [
      for (final item in SettingsCatalog.items(booru: false))
        if (item.control != null) item,
    ];
    final catalog = SettingsOnDeviceText.catalog(controlled, env);
    expect(catalog.split('\n').any((line) => line.startsWith('search.hideTags |') && line.endsWith('now: 2 tags')), isTrue);
    expect(catalog, isNot(contains('secret:')));
    expect(catalog, isNot(contains('browse.recent |')));
    for (final (booru, video) in [(false, false), (true, false), (true, true)]) {
      final items = [
        for (final item in SettingsCatalog.items(booru: booru, video: video))
          if (item.control != null) item,
      ];
      final prompt = GeminiNanoAssistant.prompt('make it brighter', items, env, const []);
      expect(prompt.length, lessThan(GeminiNanoAssistant.maximumPrompt), reason: 'booru: $booru, video: $video');
    }
  });

  testWidgets('ⓘ shows Use On-Device AI Only only where the model is ready, offers a download, and the caption shows', (tester) async {
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    var status = AITranslationModel.unavailable;
    var downloads = 0;
    final assistant = SettingsAssistant(send: (_) async => throw ChatError.offline, onDevice: _Engine().engine, onDeviceOnly: () => false);
    Widget card() => CupertinoApp(
      home: CupertinoPageScaffold(
        child: ListView(
          children: [
            ListenableBuilder(
              listenable: assistant,
              builder: (context, _) => SettingsAssistantCard(
                assistant: assistant,
                suggestions: const ['Read right to left like manga'],
                minHeight: 600,
                onDevice: 'Gemini Nano',
                onDeviceStatus: () async => status,
                onDeviceDownload: () async {
                  downloads++;
                  return status = AITranslationModel.downloading;
                },
                ask: (text) => assistant.ask(text, env: environment(), booru: false),
                undo: (_) {},
                open: (_) {},
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(card());

    Future<void> openInfo() async {
      await tester.tap(find.byKey(const Key('settings.assistant.info')));
      await tester.pumpAndSettle();
    }

    Future<void> close() async {
      await tester.tap(find.text(L10n.text('Done')));
      await tester.pumpAndSettle();
    }

    await openInfo();
    expect(find.text(L10n.text('assistant.footer')), findsOneWidget);
    expect(find.byKey(const Key('settings.assistant.onDeviceOnly')), findsNothing, reason: 'unsupported: no switch');
    await close();

    status = AITranslationModel.downloadable;
    await openInfo();
    final disabled = tester.widget<CupertinoSwitch>(find.byKey(const Key('settings.assistant.onDeviceOnly')));
    expect(disabled.onChanged, isNull, reason: 'it cannot be turned on before the download');
    expect(find.text(L10n.text('assistant.onDevice.downloadNote', ['Gemini Nano'])), findsOneWidget);
    await tester.tap(find.byKey(const Key('settings.assistant.onDeviceDownload')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100)); // the spinner never settles
    expect(downloads, 1, reason: 'the download starts only from this button');
    expect(find.text(L10n.text('assistant.onDevice.downloading', ['Gemini Nano'])), findsOneWidget);
    await close();

    status = AITranslationModel.available;
    await openInfo();
    expect(find.text(L10n.text('assistant.onDeviceOnly.footer', ['Gemini Nano'])), findsOneWidget);
    await tester.tap(find.byKey(const Key('settings.assistant.onDeviceOnly')));
    await tester.pumpAndSettle();
    expect(SettingsOnDeviceOnly.value, isTrue);
    SettingsOnDeviceOnly.value = false;
    await close();

    await tester.tap(find.byKey(const Key('settings.assistant.suggestion')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings.assistant.caption')), findsOneWidget);
    expect(find.text(L10n.text('assistant.onDevice.fallback', ['Gemini Nano', L10n.text('assistant.reason.offline')])), findsOneWidget);
  });
}
