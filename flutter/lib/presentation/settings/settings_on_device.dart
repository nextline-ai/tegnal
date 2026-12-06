import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../../core/chat/chat_client.dart';
import '../../core/support/l10n.dart';
import '../content/image_translation.dart' show AITranslationModel;
import '../content/reader_models.dart' show ReaderPreferences;
import 'settings_assistant.dart';
import 'settings_home.dart';

/// `SettingsAssistant.OnDeviceEngine`: an on-device model that answers as Claude does, with words and the same two
/// tools, which `SettingsAssistant.apply` then checks. On Android, Gemini Nano through ML Kit's Prompt API (AICore).
class SettingsOnDeviceEngine {
  const SettingsOnDeviceEngine({required this.name, required this.isAvailable, required this.answer});
  final String name;

  /// Whether it can answer now. Cheap, and never downloads anything.
  final Future<bool> Function() isAvailable;

  /// The request, this mode's settings and the earlier answered turns, newest last.
  final Future<ChatAssistAnswer> Function(String request, List<SettingsItem> items, SettingsEnvironment env, List<SettingsAssistantTurn> history) answer;
}

/// Use On-Device AI Only, kept on this device (never synced; in automatic backups like the other device settings), off
/// until turned on.
abstract final class SettingsOnDeviceOnly {
  static const key = 'settings.assistant.onDeviceOnly';
  static bool get value => ReaderPreferences.defaults.boolean(key) ?? false;
  static set value(bool on) => ReaderPreferences.defaults.set(key, on);
}

/// What the small model decides, before it becomes tools: settings and values, untrusted until `apply` checks them.
class SettingsOnDevicePlan {
  SettingsOnDevicePlan({List<(String id, String value)>? changes, this.reply = '', this.open}) : changes = changes ?? [];
  List<(String id, String value)> changes;
  String reply;
  String? open;

  /// As Claude answers: the changes as one `change_settings`, a page only when nothing is to change. Its words go only
  /// with a request that changes nothing (they explain why); otherwise the reply names the changes exactly, as the small
  /// model's own wording can describe one wrongly.
  ChatAssistAnswer get answer {
    final tools = <ChatAssistTool>[
      if (changes.isNotEmpty) ChatAssistTool.changing([for (final (id, value) in changes) ChatAssistChange(id, value)]),
      if (changes.isEmpty && open != null) ChatAssistTool.opening(open!),
    ];
    return ChatAssistAnswer(text: changes.isEmpty ? reply : '', tools: tools, stop: tools.isEmpty ? 'end_turn' : 'tool_use', cost: 0);
  }
}

/// Gemini Nano on the devices that have it, through the same channel as AI translation (`ImageTranslator.kt`). Its
/// status comes from AICore's `checkStatus`, which never downloads: a model that still needs its download counts as
/// unavailable until the person downloads it from the assistant's ⓘ.
abstract final class GeminiNanoAssistant {
  static const name = 'Gemini Nano';
  static const _channel = MethodChannel('work.nextline.tegnal/translation');

  /// Off in widget tests, which have no device model.
  static bool enabled = !Platform.environment.containsKey('FLUTTER_TEST');

  /// The longest prompt sent: Gemini Nano reads about 4,000 tokens in all.
  static const maximumPrompt = 11000;

  static SettingsOnDeviceEngine? get engine =>
      enabled ? SettingsOnDeviceEngine(name: name, isAvailable: () async => await status() == AITranslationModel.available, answer: answer) : null;

  /// `available`, `downloadable`, `downloading` or `unavailable` (`AITranslationModel`), without downloading.
  static Future<String> status() => enabled ? AITranslationModel.check() : Future.value(AITranslationModel.unavailable);

  /// Starts the download the device offers; only when the person asks for it.
  static Future<String> download() => AITranslationModel.check(prepare: true);

  static Future<ChatAssistAnswer> answer(String request, List<SettingsItem> items, SettingsEnvironment env, List<SettingsAssistantTurn> history) async {
    final controlled = <SettingsItem>[];
    for (final item in items) {
      if (item.control != null && !controlled.any((other) => other.id == item.id)) controlled.add(item);
    }
    final masked = SettingsOnDeviceText.maskingTags(request);
    final text = prompt(masked.request, controlled, env, history);
    if (text.length > maximumPrompt) throw const FormatException('The settings list is too long for the on-device model.');
    final output = await _channel.invokeMethod<String>('assistGenerate', {'prompt': text});
    if (output == null || output.trim().isEmpty) throw const FormatException('No answer.');
    final plan = SettingsOnDeviceText.parse(output, controlled);
    return SettingsOnDeviceText.unmaskingTags(masked.tags, plan, controlled).answer;
  }

  /// One prompt: the settings with their values, the pages, the earlier requests, then the request and the JSON to give.
  static String prompt(String request, List<SettingsItem> items, SettingsEnvironment env, List<SettingsAssistantTurn> history) {
    final language = switch (L10n.language) {
      'ko' => 'Korean',
      'ja' => 'Japanese',
      _ => 'English',
    };
    final buffer = StringBuffer()
      ..writeln('You change the settings of TEGNAL, an app for reading comics, browsing images and watching videos, for the user.')
      ..writeln('Settings, one per line as: id | name (what it does) | allowed values | now: current value')
      ..writeln(SettingsOnDeviceText.catalog(items, env))
      ..writeln('Settings pages: ${[for (final page in SettingsCategory.values) page.name].join(', ')}');
    final earlier = SettingsOnDeviceText.history(history);
    if (earlier.isNotEmpty) buffer.writeln(earlier);
    buffer
      ..writeln('Request: $request')
      ..writeln(
        'Answer with only one JSON object: {"changes": [{"id": "setting id", "value": "an allowed value"}], "open": "page id or null", "reply": "one short sentence in $language"}. '
        'Change only settings the request asks about, each to one of its allowed values. Tags may be written as TAG1, TAG2; keep them exactly. '
        'When no listed setting does what is asked, give no changes, set open to the page where it is or null, and say so in the reply.',
      );
    return buffer.toString();
  }
}

/// The texts both the prompt and its answer need, apart so tests can read them.
abstract final class SettingsOnDeviceText {
  /// The settings as the small model reads them: one line each with a control, what it may be set to and its value now
  /// (a tag list only by its size).
  static String catalog(List<SettingsItem> items, SettingsEnvironment env) => [
    for (final item in items)
      if (item.control case final control?)
        '${item.id} | ${item.assistantTitle}${item.hint == null ? '' : ' (${item.hint})'} | ${allowed(control)} | now: '
            '${control.kind == SettingsControlKind.tags ? '${SettingsControl.tags(control.get(env)).length} tags' : control.modelName(control.get(env))}',
  ].join('\n');

  static String allowed(SettingsControl control) => switch (control.kind) {
    SettingsControlKind.toggle => 'on/off',
    SettingsControlKind.choice => [for (final (value, _) in control.options) control.modelName(value)].join('/'),
    SettingsControlKind.number => '${control.lower}-${control.upper}',
    SettingsControlKind.tags => 'tags separated by spaces',
  };

  /// The earlier answered requests and what they changed.
  static String history(List<SettingsAssistantTurn> turns) => [
    for (final turn in turns)
      'Earlier request: ${turn.request} → changed: ${turn.undone
          ? 'undone'
          : turn.changes.isEmpty
          ? 'nothing'
          : [for (final change in turn.changes) '${change.itemID} to ${change.to}'].join(', ')}',
  ].join('\n');

  /// The JSON the model gave, read leniently: unknown ids and values stay for `apply` to refuse and report.
  static SettingsOnDevicePlan parse(String output, List<SettingsItem> items) {
    final start = output.indexOf('{'), end = output.lastIndexOf('}');
    if (start < 0 || end <= start) throw const FormatException('No JSON in the answer.');
    final json = jsonDecode(output.substring(start, end + 1));
    if (json is! Map) throw const FormatException('The answer is not an object.');
    final plan = SettingsOnDevicePlan(reply: json['reply'] is String ? (json['reply'] as String).trim() : '');
    final open = json['open'];
    if (open is String && open.isNotEmpty && open != 'null' && open != 'none') plan.open = open;
    if (json['changes'] case final List changes) {
      for (final change in changes) {
        if (change is! Map || change['id'] is! String) continue;
        final value = change['value'];
        final text = value is String
            ? value
            : value is bool
            ? (value ? 'on' : 'off')
            : value is num
            ? '${value.round()}'
            : null;
        if (text != null && !plan.changes.any((other) => other.$1 == change['id'])) plan.changes.add((change['id'] as String, text));
      }
    }
    // The small model sometimes names a setting by its id; the reply names it as the screen does.
    for (final item in items) {
      plan.reply = plan.reply.replaceAll(item.id, item.title);
    }
    return plan;
  }

  /// Tags as the request wrote them, such as "male:males_only": the model can mistype them.
  static List<String> requestTags(String request) => [
    for (final token in request.split(RegExp('[\\s,;"\'“”‘’「」『』()]+')))
      if (_isTag(token.replaceAll(RegExp(r'^[-.!?。、]+|[-.!?。、]+$'), ''))) token.replaceAll(RegExp(r'^[-.!?。、]+|[-.!?。、]+$'), ''),
  ];

  static bool _isTag(String token) {
    if (token.length <= 2 || token.codeUnits.any((unit) => unit > 0x7F)) return false;
    return token.contains('_') || (token.contains(':') && !token.startsWith(':') && !token.endsWith(':'));
  }

  /// The request with each tag it writes swapped for TAG1, TAG2…, so the model cannot mistype them.
  static ({String request, List<String> tags}) maskingTags(String request) {
    final tags = <String>[];
    var masked = request;
    for (final tag in requestTags(request)) {
      if (tags.contains(tag)) continue;
      tags.add(tag);
      masked = masked.replaceAll(tag, 'TAG${tags.length}');
    }
    return (request: masked, tags: tags);
  }

  /// Puts the request's tags back into tag settings; other values pass through unchanged.
  static SettingsOnDevicePlan unmaskingTags(List<String> tags, SettingsOnDevicePlan plan, List<SettingsItem> items) {
    if (tags.isEmpty) return plan;
    plan.changes = [
      for (final (id, value) in plan.changes)
        if (items.where((item) => item.id == id).firstOrNull?.control?.kind == SettingsControlKind.tags)
          (id, _named(value, tags).isEmpty ? tags.join(' ') : _named(value, tags).join(' '))
        else
          (id, value),
    ];
    // Higher numbers first, so TAG1 does not eat the start of TAG10.
    for (var index = tags.length - 1; index >= 0; index--) {
      plan.reply = plan.reply.replaceAll('TAG${index + 1}', tags[index]);
    }
    return plan;
  }

  static List<String> _named(String value, List<String> tags) => [
    for (final token in SettingsControl.tags(value))
      if (_tagNumber(token) case final number? when number >= 1 && number <= tags.length) tags[number - 1],
  ];

  static int? _tagNumber(String token) => token.toUpperCase().startsWith('TAG') ? int.tryParse(token.substring(3)) : null;
}
