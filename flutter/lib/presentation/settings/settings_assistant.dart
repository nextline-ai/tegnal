import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import '../../core/chat/chat_client.dart';
import '../../core/chat/chat_models.dart';
import '../../core/support/l10n.dart';
import '../chat/chat_views.dart' show ChatFormat;
import 'settings_home.dart';
import 'settings_on_device.dart';

/// `SettingsAssistant`: changes settings from a request in the user's own words, and answers questions about them,
/// with Claude through the chat server (`POST /v1/assist`, docs/features/settings-assistant.md). Each question is
/// charged to the AI chatbot credits; the prompt stays on the server, and the app sends only this mode's settings list
/// and their values now (a tag list's size, never its tags). Each request shows what changed, and Undo puts it back.
///
/// Where Gemini Nano is ready, it answers instead when Claude cannot (offline, out of credits, the server off or
/// failing: the answer says so and costs nothing), or always when Use On-Device AI Only is on (then nothing is sent).
/// Both engines' answers go through the same [apply], so they change, report and undo alike.
class SettingsAssistant extends ChangeNotifier {
  SettingsAssistant({this.send, this.onDevice, bool Function()? onDeviceOnly}) : onDeviceOnly = onDeviceOnly ?? (() => SettingsOnDeviceOnly.value);

  /// With this device's own on-device engine (Gemini Nano, where AICore has it).
  SettingsAssistant.device({this.send}) : onDevice = GeminiNanoAssistant.engine, onDeviceOnly = (() => SettingsOnDeviceOnly.value);

  /// The network seam: the chat store in the app, a stub in tests.
  SettingsAssistantSend? send;

  /// The on-device engine this device may have.
  SettingsOnDeviceEngine? onDevice;

  /// Use On-Device AI Only: the stored switch in the app, a stub in tests.
  bool Function() onDeviceOnly;

  /// The on-device engine when it can answer now: the switch in ⓘ and the automatic fallback use it only then.
  Future<SettingsOnDeviceEngine?> availableOnDevice() async {
    final engine = onDevice;
    if (engine == null) return null;
    try {
      return await engine.isAvailable() ? engine : null;
    } on Object {
      return null;
    }
  }

  final List<SettingsAssistantTurn> _turns = [];
  List<SettingsAssistantTurn> get turns => List.unmodifiable(_turns);
  bool get busy => _turns.any((turn) => turn.pending);

  /// Answered turns sent back with a request: the server keeps the newest 7 messages, three turns and the new question.
  static const historyTurns = 3;
  static const maximumRequest = 1000;
  static const maximumAnswer = 4000;

  /// What the app did with one tool, for the model (the server takes up to 2,000 characters).
  static const maximumResult = 2000;

  static int _nextID = 0;

  /// A turn made outside [ask], for tests of the history.
  @visibleForTesting
  static SettingsAssistantTurn debugTurn(String request) => SettingsAssistantTurn._(++_nextID, request);

  Future<void> ask(String request, {required SettingsEnvironment env, required bool booru, bool video = false}) async {
    final text = request.trim().characters.take(maximumRequest).toString();
    if (text.isEmpty || busy) return;
    final items = SettingsCatalog.items(booru: booru, video: video);
    final pages = SettingsCategory.shown(video: video);
    final wire = ChatAssistRequest(
      locale: L10n.language,
      catalog: catalog(
        items,
        pages: pages,
        mode: mode(booru: booru, video: video),
      ),
      values: values(items, env),
      messages: messages(_turns, text),
    );
    final turn = SettingsAssistantTurn._(++_nextID, text);
    _turns.add(turn);
    notifyListeners();
    final local = await availableOnDevice();
    if (onDeviceOnly()) {
      // Nothing goes to the server: on-device, or a message saying it cannot answer now.
      if (local != null) {
        await _answerOnDevice(local, text, turn, items: items, pages: pages, env: env, insteadOf: null);
      } else {
        turn
          ..failed = true
          ..reply = L10n.text('assistant.onDevice.unavailable');
      }
      turn.pending = false;
      notifyListeners();
      return;
    }
    final send = this.send ?? env.chatStore.assist;
    try {
      final answer = await send(wire);
      if (answer.refused) {
        turn
          ..failed = true
          ..reply = L10n.text('assistant.error.refused');
      } else {
        _record(answer, turn, items: items, pages: pages, env: env);
      }
    } on Object catch (error) {
      final failure = error is ChatError ? error : ChatError.offline;
      if (local != null) {
        await _answerOnDevice(local, text, turn, items: items, pages: pages, env: env, insteadOf: failure);
      } else {
        _fail(turn, failure, env);
      }
    }
    turn.pending = false;
    notifyListeners();
  }

  void _fail(SettingsAssistantTurn turn, ChatError failure, SettingsEnvironment env) {
    turn
      ..failed = true
      ..outOfCredits = failure == ChatError.credits
      ..reply = message(failure, credits: failure == ChatError.credits ? env.chatStore.credits : null);
  }

  /// Applies an answer from either engine and keeps it for the next request's history.
  void _record(
    ChatAssistAnswer answer,
    SettingsAssistantTurn turn, {
    required List<SettingsItem> items,
    required List<SettingsCategory> pages,
    required SettingsEnvironment env,
    String? onDevice,
    ChatError? insteadOf,
  }) {
    final applied = apply(answer.tools, items: items, pages: pages, env: env);
    turn
      ..answered = true
      ..answerText = answer.text
      ..tools = answer.tools
      ..results = applied.results
      ..changes = applied.changes
      ..open = applied.open
      ..reply = reply(answer.text, applied)
      ..onDevice = onDevice
      ..fallbackReason = insteadOf == null ? null : reason(insteadOf);
  }

  /// The on-device engine's answer, free and on this device. When it was Claude's stand-in and fails too, the reply is
  /// Claude's own error, as without it.
  Future<void> _answerOnDevice(
    SettingsOnDeviceEngine engine,
    String text,
    SettingsAssistantTurn turn, {
    required List<SettingsItem> items,
    required List<SettingsCategory> pages,
    required SettingsEnvironment env,
    required ChatError? insteadOf,
  }) async {
    final answered = [
      for (final other in _turns)
        if (other.answered && other.id != turn.id) other,
    ];
    final history = answered.length > 2 ? answered.sublist(answered.length - 2) : answered;
    try {
      final answer = await engine.answer(text, items, env, history);
      _record(answer, turn, items: items, pages: pages, env: env, onDevice: engine.name, insteadOf: insteadOf);
    } on Object {
      if (insteadOf != null) {
        _fail(turn, insteadOf, env);
      } else {
        turn
          ..failed = true
          ..reply = L10n.text('assistant.onDevice.unavailable');
      }
    }
  }

  void undo(int id, {required SettingsEnvironment env, required bool booru, bool video = false}) {
    final turn = _turns.where((turn) => turn.id == id).firstOrNull;
    if (turn == null || turn.undone) return;
    final items = <String, SettingsItem>{};
    for (final item in SettingsCatalog.items(booru: booru, video: video)) {
      items.putIfAbsent(item.id, () => item);
    }
    for (final change in turn.changes.reversed) {
      items[change.itemID]?.control?.set(env, change.previous);
    }
    turn.undone = true;
    notifyListeners();
  }

  void clear() {
    _turns.removeWhere((turn) => !turn.pending);
    notifyListeners();
  }

  // MARK: Applying an answer

  /// Applies `change_settings` only to listed settings, each to a value it allows and only when it differs (a setting
  /// named twice keeps the last value), and takes an `open_page` page only when this mode's Settings has it.
  static SettingsAssistantApplied apply(
    List<ChatAssistTool> tools, {
    required List<SettingsItem> items,
    required List<SettingsCategory> pages,
    required SettingsEnvironment env,
  }) {
    final applied = SettingsAssistantApplied();
    for (final tool in tools) {
      switch (tool.name) {
        case ChatAssistTool.change:
          final lines = <String>[];
          for (final change in tool.changes) {
            final item = items.where((item) => item.id == change.id).firstOrNull;
            if (item == null) {
              lines.add('${change.id}: no such setting');
              applied.notChanged.add(change.id);
              continue;
            }
            final control = item.control;
            if (control == null) {
              lines.add("${change.id}: can't be changed here, only on its page");
              applied.notChanged.add(item.title);
              continue;
            }
            final value = control.normalized(change.value);
            if (value == null) {
              lines.add('${change.id}: "${change.value}" is not an allowed value');
              applied.notChanged.add(item.title);
              continue;
            }
            final before = control.get(env);
            control.set(env, value);
            final after = control.get(env);
            if (after == before) {
              lines.add('${change.id}: already ${described(control, after)}');
              continue;
            }
            lines.add('${change.id}: changed from ${described(control, before)} to ${described(control, after)}');
            final earlier = applied.changes.indexWhere((one) => one.itemID == change.id);
            if (earlier >= 0) {
              final first = applied.changes.removeAt(earlier);
              if (first.previous == after) continue;
              applied.changes.add(
                SettingsAssistantChange(itemID: change.id, title: item.title, from: first.from, to: _display(control, after), previous: first.previous),
              );
            } else {
              applied.changes.add(
                SettingsAssistantChange(itemID: change.id, title: item.title, from: _display(control, before), to: _display(control, after), previous: before),
              );
            }
          }
          applied.results.add(lines.join('; ').characters.take(maximumResult).toString());
        case ChatAssistTool.open:
          final page = SettingsCategory.values.where((category) => category.name == tool.page).firstOrNull;
          if (page != null && pages.contains(page)) {
            applied.open = page;
            applied.results.add('a button that opens ${page.name} is shown');
          } else {
            applied.results.add('no page ${tool.page ?? ''} in this mode');
          }
        default:
          applied.results.add('unknown tool');
      }
    }
    return applied;
  }

  /// The model's words; when it wrote none, the changes by name. Settings it asked for that could not change are named
  /// after its words, so a reply never claims a change that did not happen.
  static String reply(String text, SettingsAssistantApplied applied) {
    var reply = text.trim();
    if (reply.isEmpty && applied.changes.isNotEmpty) reply = L10n.text('Changed %@.', [applied.changes.map((change) => change.title).join(', ')]);
    if (applied.notChanged.isNotEmpty) {
      final names = <String>[];
      for (final name in applied.notChanged) {
        if (!names.contains(name)) names.add(name);
      }
      reply += (reply.isEmpty ? '' : '\n') + L10n.text('assistant.notChanged', [names.join(', ')]);
    }
    return reply.isEmpty ? L10n.text('Nothing was changed. Try saying which setting and how.') : reply;
  }

  // MARK: What the server is sent

  static String mode({required bool booru, required bool video}) => video ? 'video' : (booru ? 'images' : 'comics');

  /// The settings list: this mode's pages, then each setting as `id | name on screen | English name: what it does |
  /// page | allowed values` ("-" for one only its page changes). It changes only with the mode, the language and the
  /// app, so the server caches it; the values now go separately.
  static String catalog(List<SettingsItem> items, {required List<SettingsCategory> pages, required String mode}) {
    final lines = ['mode: $mode', 'pages (id = name on screen):', for (final page in pages) '${page.name} = ${page.title}'];
    lines.add('settings (id | name on screen | English name: what it does | page | allowed values):');
    final seen = <String>{};
    for (final item in items) {
      if (!seen.add(item.id)) continue;
      final english = item.assistantTitle + (item.hint == null ? '' : ': ${item.hint}');
      lines.add([item.id, item.title, english, item.category.name, item.control == null ? '-' : allowed(item.control!)].join(' | '));
    }
    return lines.join('\n');
  }

  /// Each changeable setting's value now, `id=value`. A tag list is only its size: the user's own tags stay on the device.
  static String values(List<SettingsItem> items, SettingsEnvironment env) {
    final seen = <String>{};
    return [
      for (final item in items)
        if (item.control case final control? when seen.add(item.id)) '${item.id}=${described(control, control.get(env))}',
    ].join('\n');
  }

  /// The answered turns (newest three) as messages, each answer's tools followed by what the app did with them, then the
  /// new request with the results of the answer before it.
  static List<ChatAssistMessage> messages(List<SettingsAssistantTurn> turns, String request) {
    final messages = <ChatAssistMessage>[];
    List<String>? results;
    final answered = turns.where((turn) => turn.answered).toList();
    for (final turn in answered.skip(answered.length > historyTurns ? answered.length - historyTurns : 0)) {
      messages
        ..add(ChatAssistMessage(role: 'user', text: turn.request, results: results))
        ..add(
          ChatAssistMessage(role: 'assistant', text: turn.answerText.characters.take(maximumAnswer).toString(), tools: turn.tools.isEmpty ? null : turn.tools),
        );
      results = turn.tools.isEmpty
          ? null
          : [
              for (var index = 0; index < turn.tools.length; index++)
                switch (index < turn.results.length ? turn.results[index] : 'not done') {
                  final result when turn.undone && turn.tools[index].name == ChatAssistTool.change =>
                    '$result; then the user undid these changes'.characters.take(maximumResult).toString(),
                  final result => result,
                },
            ];
    }
    messages.add(ChatAssistMessage(role: 'user', text: request, results: results));
    return messages;
  }

  /// The word the model uses for a value: the stored one, or its model name when that is one word.
  static String token(SettingsControl control, String value) {
    final name = control.modelName(value);
    return name.contains(' ') ? value : name;
  }

  /// A value as the model reads it; a tag list only by its size, so the user's own tags stay on the device.
  static String described(SettingsControl control, String value) {
    if (control.kind == SettingsControlKind.tags) return '${SettingsControl.tags(value).length} tags';
    return token(control, value);
  }

  /// The values a setting allows, as the model reads them.
  static String allowed(SettingsControl control) => switch (control.kind) {
    SettingsControlKind.toggle => 'on, off',
    SettingsControlKind.choice => [
      for (final (value, title) in control.options)
        () {
          final name = control.modelName(value);
          final description = name.contains(' ') ? '$title, $name' : title;
          final word = token(control, value);
          return word == description ? word : '$word = $description';
        }(),
    ].join('; '),
    SettingsControlKind.number => 'a number from ${control.lower} to ${control.upper}',
    SettingsControlKind.tags => 'tags separated by spaces, with underscores inside a tag',
  };

  static String _display(SettingsControl control, String value) {
    if (control.kind == SettingsControlKind.tags) return value.isEmpty ? L10n.text('None') : value;
    return control.display(value);
  }

  /// The line under an on-device answer: which engine, and why Claude was not used when it stood in.
  static String? caption(SettingsAssistantTurn turn) {
    final name = turn.onDevice;
    if (name == null) return null;
    final why = turn.fallbackReason;
    return why == null ? L10n.text('assistant.onDevice.answered', [name]) : L10n.text('assistant.onDevice.fallback', [name, why]);
  }

  /// Why Claude could not answer, in a few words.
  static String reason(ChatError failure) => L10n.text(switch (failure.kind) {
    ChatErrorKind.offline => 'assistant.reason.offline',
    ChatErrorKind.credits => 'assistant.reason.credits',
    ChatErrorKind.budget => 'assistant.reason.budget',
    ChatErrorKind.off || ChatErrorKind.closed => 'assistant.reason.off',
    ChatErrorKind.token ||
    ChatErrorKind.badCode ||
    ChatErrorKind.expired ||
    ChatErrorKind.used ||
    ChatErrorKind.full ||
    ChatErrorKind.needsCode => 'assistant.reason.signIn',
    ChatErrorKind.rate => 'assistant.reason.busy',
    _ => 'assistant.reason.server',
  });

  /// What a failed request says: offline, out of credits (what is left and when the week's credits come back, as the
  /// chat says it), the month's budget, off, or try again.
  static String message(ChatError failure, {ChatCredits? credits}) {
    if (failure == ChatError.credits) {
      if (credits == null) return L10n.text('chat.error.credits');
      final left = L10n.text('chat.error.creditsLeft', [ChatFormat.count(credits.left)]);
      final reset = credits.resetsAt;
      return reset == null ? left : '$left ${L10n.text('chat.error.creditsReset', [ChatFormat.reset(reset)])}';
    }
    return switch (failure.kind) {
      ChatErrorKind.offline => L10n.text('chat.error.offline'),
      ChatErrorKind.budget => L10n.text('chat.error.budget'),
      ChatErrorKind.off || ChatErrorKind.closed => L10n.text('assistant.error.off'),
      ChatErrorKind.request => L10n.text('This request is too long. Try a shorter one.'),
      _ => L10n.text('chat.error.upstream'),
    };
  }
}

typedef SettingsAssistantSend = Future<ChatAssistAnswer> Function(ChatAssistRequest request);

/// One setting a request changed, as the card shows it, with the stored value before it for Undo.
class SettingsAssistantChange {
  SettingsAssistantChange({required this.itemID, required this.title, required this.from, required this.to, required this.previous}) : id = ++_next;
  static int _next = 0;
  final int id;
  final String itemID;
  final String title;
  final String from;
  final String to;

  /// The stored value before the change, for Undo.
  final String previous;
}

/// One request and what came of it.
class SettingsAssistantTurn {
  SettingsAssistantTurn._(this.id, this.request);
  final int id;
  final String request;
  String reply = '';
  List<SettingsAssistantChange> changes = const [];

  /// A page the answer offers to open.
  SettingsCategory? open;
  bool failed = false;
  bool undone = false;
  bool pending = true;

  /// The server answered (not refused, not failed): the turn goes back with the next request.
  bool answered = false;

  /// What the model wrote and called, as it goes back in the history.
  String answerText = '';
  List<ChatAssistTool> tools = const [];

  /// What the app really did with each tool, in the tools' order (for the model, in English).
  List<String> results = const [];

  /// Not enough credits: the reply says what is left and when the week's credits come back.
  bool outOfCredits = false;

  /// The on-device engine that answered ("Gemini Nano"), null for Claude.
  String? onDevice;

  /// Why Claude was not used, when the on-device engine answered in its place (shown on the answer).
  String? fallbackReason;
}

/// What applying an answer's tools did.
class SettingsAssistantApplied {
  final List<SettingsAssistantChange> changes = [];
  SettingsCategory? open;

  /// One line per tool for the model, in the tools' order.
  final List<String> results = [];

  /// Settings the answer asked to change that could not be, by their names on screen (or ids when unknown).
  final List<String> notChanged = [];
}
