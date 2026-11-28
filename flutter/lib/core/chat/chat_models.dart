import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:collection/collection.dart';

import '../support/l10n.dart';
import '../support/swift_json.dart' show uuidString;

// AI 챗봇 (beta): the shapes the chat server sends and takes (`docs/features/chatbots.md` §2.1, §3, §4), as
// `ChatModels.swift` has them. Everything here is plain data.

const _deep = DeepCollectionEquality();

/// Any JSON value in the shapes `jsonDecode` gives: whole numbers become `int`, so they go back to the server as integers
/// (it checks `Number.isInteger`).
Object? chatJson(Object? value) => switch (value) {
  final double number when number.isFinite && number == number.roundToDouble() && number.abs() < 9e15 => number.toInt(),
  final List<Object?> list => [for (final item in list) chatJson(item)],
  final Map<Object?, Object?> map => {for (final entry in map.entries) '${entry.key}': chatJson(entry.value)},
  _ => value,
};

String? _string(Object? value) => value is String ? value : null;
int? _int(Object? value) => value is int ? value : (value is double && value == value.roundToDouble() ? value.toInt() : null);
bool? _bool(Object? value) => value is bool ? value : null;
List<String>? _strings(Object? value) => value is List && value.every((item) => item is String) ? value.cast<String>() : null;
Map<String, Object?>? _object(Object? value) => value is Map ? value.map((key, value) => MapEntry('$key', value)) : null;

String _trim(String text) => text.trim();

// MARK: - Text in several languages

/// A text field: a plain string, or `{ko, en, ja, …}`. Shown in the device language, else English, else the authoring
/// language (Korean), else any other in a fixed order.
class ChatText {
  ChatText(String text) : values = {'': text};
  ChatText.values(this.values);
  final Map<String, String> values;

  static ChatText? parse(Object? json) {
    if (json is String) return ChatText(json);
    if (json is Map && json.values.every((value) => value is String)) {
      return ChatText.values({for (final entry in json.entries) '${entry.key}': entry.value as String});
    }
    return null;
  }

  Object toJson() => values.length == 1 && values.containsKey('')
      ? values['']!
      : {
          for (final entry in values.entries)
            if (entry.key.isNotEmpty) entry.key: entry.value,
        };

  /// Empty strings count as missing, so a notice of `{"ko": ""}` shows nothing.
  String resolved([String? language]) {
    language ??= L10n.language;
    final filled = {
      for (final entry in values.entries)
        if (entry.value.trim().isNotEmpty) entry.key: entry.value,
    };
    if (filled[''] case final plain?) return plain;
    final base = language.split(RegExp('[-_]')).first;
    for (final key in [language, base, 'en', 'ko']) {
      if (filled[key] case final value?) return value;
    }
    final keys = filled.keys.toList()..sort();
    return keys.isEmpty ? '' : filled[keys.first]!;
  }

  String get text => resolved();
  bool get isEmpty => resolved().isEmpty;

  @override
  bool operator ==(Object other) => other is ChatText && const MapEquality<String, String>().equals(other.values, values);
  @override
  int get hashCode => const MapEquality<String, String>().hash(values);
}

// MARK: - Bots (§2.1 public fields)

class ChatMinBuild {
  const ChatMinBuild({this.ios, this.android});
  final int? ios;
  final int? android;
  static ChatMinBuild? parse(Object? json) => switch (_object(json)) {
    final map? => ChatMinBuild(ios: _int(map['ios']), android: _int(map['android'])),
    _ => null,
  };
  Map<String, Object?> toJson() => {'ios': ?ios, 'android': ?android};
}

class ChatBot {
  ChatBot({
    required this.id,
    this.revision = 0,
    this.safe = true,
    this.order = 0,
    required this.name,
    this.summary,
    this.greeting,
    this.avatar,
    this.color,
    this.product,
    this.minBuild,
    this.capabilities = const [],
    this.description,
    this.hashtags = const [],
    this.starts = const [],
    this.images = const [],
    this.userName,
  });

  final String id;
  final int revision;

  /// Open to everyone. An unsafe bot (`false`, the default) is listed only on devices that entered the invite code.
  final bool safe;
  final double order;
  final ChatText name;
  final ChatText? summary;
  final ChatText? greeting;
  final String? avatar;

  /// Six hexadecimal digits.
  final String? color;

  /// The shop item (`kind: chatbot`) that opens this bot. Null: free.
  final String? product;
  final ChatMinBuild? minBuild;
  final List<String> capabilities;

  /// Long introduction (Markdown), shown only on the bot's info screen.
  final ChatText? description;
  final List<String> hashtags;

  /// Starting situations. When there are any, the chosen one's message opens the conversation instead of `greeting`.
  final List<ChatStart> starts;

  /// Pictures the bot may show with `<img name="…">` in its text.
  final List<ChatBotImage> images;

  /// What `{{user}}` becomes when the user has not set a name. Null: `{{user}}` is left as written.
  final String? userName;

  static final _hex = RegExp(r'^[0-9a-fA-F]{6}$');

  /// Lenient: optional fields that are malformed are dropped; `id` and `name` must be there. Null otherwise.
  static ChatBot? parse(Object? json) {
    final map = _object(json);
    if (map == null) return null;
    final id = _string(map['id']);
    final name = ChatText.parse(map['name']);
    if (id == null || !validID(id) || name == null) return null;
    final order = map['order'];
    final color = _string(map['color']);
    final product = _string(map['product']);
    final userName = _string(map['userName']);
    return ChatBot(
      id: id,
      name: name,
      revision: _int(map['revision']) ?? 0,
      safe: _bool(map['safe']) ?? false,
      order: order is num ? order.toDouble() : 0,
      summary: ChatText.parse(map['summary']),
      greeting: ChatText.parse(map['greeting']),
      avatar: _string(map['avatar']),
      color: color != null && _hex.hasMatch(color) ? color : null,
      product: product == null || product.isEmpty ? null : product,
      minBuild: ChatMinBuild.parse(map['minBuild']),
      capabilities: _strings(map['capabilities']) ?? const [],
      description: ChatText.parse(map['description']),
      hashtags: (_strings(map['hashtags']) ?? const []).where((tag) => tag.isNotEmpty).take(10).toList(),
      starts: [for (final item in map['starts'] is List ? map['starts'] as List : const []) ?ChatStart.parse(item)],
      images: [for (final item in map['images'] is List ? map['images'] as List : const []) ?ChatBotImage.parse(item)],
      userName: userName == null || userName.trim().isEmpty ? null : userName,
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'revision': revision,
    'safe': safe,
    'order': order,
    'name': name.toJson(),
    'summary': ?summary?.toJson(),
    'greeting': ?greeting?.toJson(),
    'avatar': ?avatar,
    'color': ?color,
    'product': ?product,
    'minBuild': ?minBuild?.toJson(),
    'capabilities': capabilities,
    'description': ?description?.toJson(),
    'hashtags': hashtags,
    'starts': [for (final start in starts) start.toJson()],
    'images': [for (final image in images) image.toJson()],
    'userName': ?userName,
  };

  /// The start with this id, else the first (as the server picks).
  ChatStart? start(String? id) => starts.where((start) => start.id == id).firstOrNull ?? starts.firstOrNull;
  ChatBotImage? image(String name) => images.where((image) => image.name == name).firstOrNull;

  static final _id = RegExp(r'^[a-z0-9-]{3,48}$');
  static bool validID(String id) => _id.hasMatch(id);

  Uri? get avatarURL {
    final url = avatar == null ? null : Uri.tryParse(avatar!);
    return url != null && url.scheme == 'https' ? url : null;
  }
}

/// A starting situation (§7.1): narration shown above the conversation, the bot's first message, a play guide and replies to suggest.
class ChatStart {
  const ChatStart({required this.id, required this.title, this.situation = '', required this.message, this.guide = '', this.suggestions = const []});
  final String id;
  final String title;
  final String situation;
  final String message;
  final String guide;
  final List<String> suggestions;

  static ChatStart? parse(Object? json) {
    final map = _object(json);
    final id = _string(map?['id']);
    if (map == null || id == null) return null;
    return ChatStart(
      id: id,
      title: _string(map['title']) ?? id,
      situation: _string(map['situation']) ?? '',
      message: _string(map['message']) ?? '',
      guide: _string(map['guide']) ?? '',
      suggestions: (_strings(map['suggestions']) ?? const []).where((text) => text.isNotEmpty).take(3).toList(),
    );
  }

  Map<String, Object?> toJson() => {'id': id, 'title': title, 'situation': situation, 'message': message, 'guide': guide, 'suggestions': suggestions};
}

class ChatBotImage {
  const ChatBotImage({required this.name, required this.url});
  final String name;
  final String url;

  static ChatBotImage? parse(Object? json) {
    final map = _object(json);
    final name = _string(map?['name']), url = _string(map?['url']);
    return name == null || url == null ? null : ChatBotImage(name: name, url: url);
  }

  Map<String, Object?> toJson() => {'name': name, 'url': url};

  /// Only https pictures load (and, in debug fixtures, the made-up host the fixture draws itself).
  Uri? get link {
    final parsed = Uri.tryParse(url);
    if (parsed == null) return null;
    if (parsed.host == ChatFixtureHost.name) return parsed;
    return parsed.scheme == 'https' ? parsed : null;
  }
}

/// The host debug fixtures use for pictures they draw themselves instead of loading.
abstract final class ChatFixtureHost {
  static const name = 'fixture.invalid';
}

/// `{{user}}` in what the bot's settings show (§7.1). Left as written when there is no name.
abstract final class ChatUserName {
  static const token = '{{user}}';
  static const maximumLength = 40;
  static String apply(String text, String? name) {
    final trimmed = name?.trim() ?? '';
    return trimmed.isEmpty ? text : text.replaceAll(token, trimmed);
  }
}

/// The capabilities this app has code for (§4). A bot that needs any other asks for an update.
enum ChatCapability {
  exercise,
  images,
  choices;

  static final known = {for (final value in values) value.name};
}

/// What a bot's card can do now.
sealed class ChatBotAvailability {
  const ChatBotAvailability();
  static ChatBotAvailability of(ChatBot bot, {required int build, required bool Function(String product) owns}) {
    if ((bot.minBuild?.android ?? 0) > build || !bot.capabilities.every(ChatCapability.known.contains)) return const ChatNeedsUpdate();
    if (bot.product case final product? when !owns(product)) return ChatLocked(product);
    return const ChatAvailable();
  }
}

class ChatAvailable extends ChatBotAvailability {
  const ChatAvailable();
  @override
  bool operator ==(Object other) => other is ChatAvailable;
  @override
  int get hashCode => 1;
}

/// A later app is needed: its `minBuild.android` is above this build, or it uses a capability this app does not know.
class ChatNeedsUpdate extends ChatBotAvailability {
  const ChatNeedsUpdate();
  @override
  bool operator ==(Object other) => other is ChatNeedsUpdate;
  @override
  int get hashCode => 2;
}

/// Opens after its shop item is bought.
class ChatLocked extends ChatBotAvailability {
  const ChatLocked(this.product);
  final String product;
  @override
  bool operator ==(Object other) => other is ChatLocked && other.product == product;
  @override
  int get hashCode => product.hashCode;
}

enum ChatAccess { code, open, closed }

/// `GET /v1/bots`.
class ChatBotList {
  ChatBotList({required this.access, this.unlocked = false, required this.dailyLimit, required this.remaining, this.notice, required this.bots});
  final ChatAccess access;

  /// This device entered the invite code: unsafe (tester) bots are listed.
  final bool unlocked;
  final int dailyLimit;
  final int remaining;
  final ChatText? notice;
  final List<ChatBot> bots;

  /// A bot not shaped like one is left out rather than hiding the list; an unknown access reads as closed.
  static ChatBotList? parse(Object? json) {
    final map = _object(json);
    if (map == null) return null;
    final seen = <String>{};
    return ChatBotList(
      access: ChatAccess.values.where((access) => access.name == map['access']).firstOrNull ?? ChatAccess.closed,
      unlocked: _bool(map['unlocked']) ?? false,
      dailyLimit: _int(map['dailyLimit']) ?? 0,
      remaining: _int(map['remaining']) ?? 0,
      notice: ChatText.parse(map['notice']),
      bots: [
        for (final item in map['bots'] is List ? map['bots'] as List : const [])
          if (ChatBot.parse(item) case final bot? when seen.add(bot.id)) bot,
      ],
    );
  }

  Map<String, Object?> toJson() => {
    'access': access.name,
    'unlocked': unlocked,
    'dailyLimit': dailyLimit,
    'remaining': remaining,
    'notice': ?notice?.toJson(),
    'bots': [for (final bot in bots) bot.toJson()],
  };
}

// MARK: - Conversation (kept on the device only)

/// A finished exercise: done or skipped, and the time spent or the drawings counted.
class ChatExerciseOutcome {
  const ChatExerciseOutcome({required this.completed, this.seconds, this.count, required this.goal});
  final bool completed;

  /// `time`: seconds spent.
  final int? seconds;

  /// `count`: drawings done.
  final int? count;
  final int goal;

  static ChatExerciseOutcome? parse(Object? json) {
    final map = _object(json);
    if (map == null || _bool(map['completed']) == null) return null;
    return ChatExerciseOutcome(completed: map['completed'] as bool, seconds: _int(map['seconds']), count: _int(map['count']), goal: _int(map['goal']) ?? 0);
  }

  Map<String, Object?> toJson() => {'completed': completed, 'seconds': ?seconds, 'count': ?count, 'goal': goal};

  @override
  bool operator ==(Object other) => other is ChatExerciseOutcome && jsonEncode(other.toJson()) == jsonEncode(toJson());
  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// One tool call in an assistant message. `result` is what happened on this device (§3.1): `completed`, `skipped`, a chosen
/// option, or null for `shown`.
class ChatToolCall {
  ChatToolCall({String? id, required this.name, required Object? input, this.result, this.outcome}) : id = id ?? uuidString(), input = chatJson(input);
  final String id;
  final String name;

  /// The input exactly as the server sent it, so the same values go back in the history.
  final Object? input;
  String? result;

  /// `exercise` on this device: how it went (shown on the finished marker). Never sent.
  ChatExerciseOutcome? outcome;

  static ChatToolCall? parse(Object? json) {
    final map = _object(json);
    final name = _string(map?['name']);
    if (map == null || name == null) return null;
    return ChatToolCall(
      id: _string(map['id']),
      name: name,
      input: map['input'],
      result: _string(map['result']),
      outcome: ChatExerciseOutcome.parse(map['outcome']),
    );
  }

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'input': input, 'result': ?result, 'outcome': ?outcome?.toJson()};
  ChatToolCall copy() => ChatToolCall.parse(toJson())!;
}

enum ChatRole { user, assistant }

class ChatMessage {
  ChatMessage({String? id, required this.role, required this.text, List<ChatToolCall>? tools, this.results, this.stop, DateTime? date, this.start, this.note})
    : id = id ?? uuidString(),
      tools = tools ?? [],
      date = date ?? DateTime.now();

  final String id;
  final ChatRole role;
  String text;

  /// Assistant only.
  List<ChatToolCall> tools;

  /// User only: the previous assistant message's tool results, in its order.
  List<String>? results;

  /// Assistant only: the server's `stop` (`end_turn`, `max_tokens`, `refusal`, …).
  String? stop;
  DateTime date;

  /// Assistant only: this is the opening message of that start (§7.1), stored as the bot's settings wrote it.
  String? start;

  /// User only: the line the app wrote when an exercise from an earlier answer finished (shown as a note, not a bubble).
  bool? note;

  bool get refused => stop == 'refusal';

  static ChatMessage? parse(Object? json) {
    final map = _object(json);
    final role = ChatRole.values.where((role) => role.name == map?['role']).firstOrNull;
    if (map == null || role == null) return null;
    final date = map['date'];
    return ChatMessage(
      id: _string(map['id']),
      role: role,
      text: _string(map['text']) ?? '',
      tools: [for (final item in map['tools'] is List ? map['tools'] as List : const []) ?ChatToolCall.parse(item)],
      results: _strings(map['results']),
      stop: _string(map['stop']),
      // Seconds since 1970, as the iOS app writes its file.
      date: date is num ? DateTime.fromMicrosecondsSinceEpoch((date * 1e6).round()) : null,
      start: _string(map['start']),
      note: _bool(map['note']),
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'role': role.name,
    'text': text,
    'tools': [for (final tool in tools) tool.toJson()],
    'results': ?results,
    'stop': ?stop,
    'date': date.microsecondsSinceEpoch / 1e6,
    'start': ?start,
    'note': ?note,
  };

  ChatMessage copy() => ChatMessage.parse(toJson())!;

  @override
  bool operator ==(Object other) => other is ChatMessage && _deep.equals(other.toJson(), toJson());
  @override
  int get hashCode => _deep.hash(toJson());
}

// MARK: - The request (§3.1)

class ChatWireMessage {
  ChatWireMessage({required this.role, required this.text, this.tools, this.results});
  final ChatRole role;
  final String text;
  final List<({String name, Object? input})>? tools;
  List<String>? results;

  Map<String, Object?> toJson() => {
    'role': role.name,
    'text': text,
    if (tools case final tools?)
      'tools': [
        for (final tool in tools) {'name': tool.name, 'input': chatJson(tool.input)},
      ],
    'results': ?results,
  };
}

class ChatWireRequest {
  ChatWireRequest({required this.bot, required this.locale, this.start, this.user, required this.messages});
  final String bot;
  final String locale;

  /// §7.2: the chosen start's id, for a bot with starts.
  final String? start;

  /// §7.2: the user's name (at most 40 characters), when there is one.
  final String? user;
  final List<ChatWireMessage> messages;

  static const maximumBytes = 64 * 1024;
  static const maximumUserText = 2000;
  static const maximumResultText = 200;

  Map<String, Object?> toJson() => {
    'bot': bot,
    'locale': locale,
    'start': ?start,
    'user': ?user,
    'messages': [for (final message in messages) message.toJson()],
  };

  List<int> encode() => utf8.encode(jsonEncode(toJson()));

  /// The stored history as the server takes it. Oldest messages are dropped until the body fits, always starting on a
  /// user message with text (the server does the same with its own window); the start's opening message (§7.2) stays
  /// in front while nothing after it had to be dropped. Assistant text has `{{user}}` filled in. Null when nothing can
  /// be sent.
  static ChatWireRequest? make({required String bot, required String locale, String? start, String? user, required List<ChatMessage> history}) {
    final trimmedUser = user?.trim().characters.take(ChatUserName.maximumLength).toString();
    final name = trimmedUser == null || trimmedUser.isEmpty ? null : trimmedUser;
    ChatWireMessage wire(ChatMessage message) => switch (message.role) {
      ChatRole.assistant => ChatWireMessage(
        role: ChatRole.assistant,
        text: ChatUserName.apply(message.text, name),
        tools: message.tools.isEmpty ? null : [for (final tool in message.tools) (name: tool.name, input: tool.input)],
      ),
      ChatRole.user => ChatWireMessage(
        role: ChatRole.user,
        text: message.text.characters.take(maximumUserText).toString(),
        results: message.results == null ? null : [for (final result in message.results!) result.characters.take(maximumResultText).toString()],
      ),
    };
    if (history.isEmpty || history.last.role != ChatRole.user) return null;
    final opening = history.first.role == ChatRole.assistant && history.first.start != null ? wire(history.first) : null;
    bool fits(ChatWireRequest request) => request.encode().length <= maximumBytes;
    var first = 0;
    while (first < history.length) {
      // Start on a user message with text; its results (if any) have nothing to pair with any more.
      while (first < history.length && !(history[first].role == ChatRole.user && _trim(history[first].text).isNotEmpty)) {
        first += 1;
      }
      if (first >= history.length) break;
      if (first == 1 && opening != null) {
        final request = ChatWireRequest(
          bot: bot,
          locale: locale,
          start: start,
          user: name,
          messages: [opening, for (final message in history.skip(first)) wire(message)],
        );
        if (fits(request)) return request;
      }
      final messages = [for (final message in history.skip(first)) wire(message)];
      messages[0].results = null;
      final request = ChatWireRequest(bot: bot, locale: locale, start: start, user: name, messages: messages);
      if (fits(request)) return request;
      first += 1;
    }
    return null;
  }
}

// MARK: - The answer (§3.2)

/// One server-sent event: its `event:` name (`message` when it has none) and its `data:` lines joined by newlines.
class ChatSSEEvent {
  const ChatSSEEvent(this.event, this.data);
  final String event;
  final String data;
  @override
  bool operator ==(Object other) => other is ChatSSEEvent && other.event == event && other.data == data;
  @override
  int get hashCode => Object.hash(event, data);
  @override
  String toString() => 'ChatSSEEvent($event, $data)';
}

sealed class ChatEvent {
  const ChatEvent();

  /// Null for an event this app does not know, or one whose data is not shaped as expected: it is skipped.
  static ChatEvent? from(ChatSSEEvent event) {
    Object? data;
    try {
      data = jsonDecode(event.data);
    } on FormatException {
      data = null;
    }
    final map = _object(data);
    switch (event.event) {
      case 'text':
        final delta = _string(map?['delta']);
        return delta == null ? null : ChatTextEvent(delta);
      case 'tool':
        final name = _string(map?['name']);
        return name == null || map == null || !map.containsKey('input') ? null : ChatToolEvent(name, map['input']);
      case 'done':
        return ChatDoneEvent(remaining: _int(map?['remaining']), stop: _string(map?['stop']));
      case 'error':
        return ChatErrorEvent(_string(map?['error']) ?? 'upstream');
      default:
        return null;
    }
  }
}

class ChatTextEvent extends ChatEvent {
  const ChatTextEvent(this.delta);
  final String delta;
  @override
  bool operator ==(Object other) => other is ChatTextEvent && other.delta == delta;
  @override
  int get hashCode => delta.hashCode;
  @override
  String toString() => 'text($delta)';
}

class ChatToolEvent extends ChatEvent {
  ChatToolEvent(this.name, Object? input) : input = chatJson(input);
  final String name;
  final Object? input;
  @override
  bool operator ==(Object other) => other is ChatToolEvent && other.name == name && _deep.equals(other.input, input);
  @override
  int get hashCode => Object.hash(name, _deep.hash(input));
  @override
  String toString() => 'tool($name, $input)';
}

class ChatDoneEvent extends ChatEvent {
  const ChatDoneEvent({this.remaining, this.stop});
  final int? remaining;
  final String? stop;
  @override
  bool operator ==(Object other) => other is ChatDoneEvent && other.remaining == remaining && other.stop == stop;
  @override
  int get hashCode => Object.hash(remaining, stop);
  @override
  String toString() => 'done($remaining, $stop)';
}

class ChatErrorEvent extends ChatEvent {
  const ChatErrorEvent(this.code);
  final String code;
  @override
  bool operator ==(Object other) => other is ChatErrorEvent && other.code == code;
  @override
  int get hashCode => code.hashCode;
}

// MARK: - Errors (§3)

enum ChatErrorKind {
  /// 403 `code` from `/v1/redeem`: the invite code is wrong.
  badCode,

  /// 403 `code` from `/v1/chat`: a tester bot, and this device has not entered the code (or it was withdrawn).
  needsCode,

  /// 403 `closed`: the beta is closed for now.
  closed,

  /// 403 `full`: no more devices can join.
  full,

  /// 429 `rate`: too many wrong codes.
  rate,

  /// 401 `token`: this device must join again.
  token,

  /// 429 `daily`: today's messages are used up.
  daily,

  /// 429 `budget`: this month's budget is used up.
  budget,

  /// 404 `bot`: the bot is gone.
  bot,

  /// 400 `request`: the conversation could not be read.
  request,

  /// 502 `upstream` or an `error` event: the reply could not be made.
  upstream,
  offline,
  server,
}

class ChatError implements Exception {
  const ChatError(this.kind, [this.status = 0]);
  final ChatErrorKind kind;

  /// `server` only: the HTTP status.
  final int status;

  static const badCode = ChatError(ChatErrorKind.badCode);
  static const needsCode = ChatError(ChatErrorKind.needsCode);
  static const closed = ChatError(ChatErrorKind.closed);
  static const full = ChatError(ChatErrorKind.full);
  static const rate = ChatError(ChatErrorKind.rate);
  static const token = ChatError(ChatErrorKind.token);
  static const daily = ChatError(ChatErrorKind.daily);
  static const budget = ChatError(ChatErrorKind.budget);
  static const bot = ChatError(ChatErrorKind.bot);
  static const request = ChatError(ChatErrorKind.request);
  static const upstream = ChatError(ChatErrorKind.upstream);
  static const offline = ChatError(ChatErrorKind.offline);
  static ChatError server(int status) => ChatError(ChatErrorKind.server, status);

  static ChatError from({String? code, required int status}) => switch (code) {
    'code' => badCode,
    'closed' => closed,
    'full' => full,
    'rate' => rate,
    'token' => token,
    'daily' => daily,
    'budget' => budget,
    'bot' => bot,
    'request' => request,
    'upstream' => upstream,
    _ => status == 401 ? token : server(status),
  };

  String get message => switch (kind) {
    ChatErrorKind.badCode => L10n.text('chat.error.code'),
    ChatErrorKind.server => L10n.text('chat.error.server', ['$status']),
    _ => L10n.text('chat.error.${kind.name}'),
  };

  /// Sending the same history again may work.
  bool get retryable => const {ChatErrorKind.upstream, ChatErrorKind.offline, ChatErrorKind.server, ChatErrorKind.token}.contains(kind);

  @override
  bool operator ==(Object other) => other is ChatError && other.kind == kind && other.status == status;
  @override
  int get hashCode => Object.hash(kind, status);
  @override
  String toString() => kind == ChatErrorKind.server ? 'ChatError.server($status)' : 'ChatError.${kind.name}';
}
