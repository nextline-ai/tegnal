import 'dart:convert';
import 'dart:math' as math;

import 'package:characters/characters.dart';
import 'package:collection/collection.dart';

import '../support/l10n.dart';
import '../support/swift_json.dart' show uuidString;
import 'chat_capabilities.dart';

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
    this.poses = const [],
    this.userName,
    this.view = ChatView.chat,
    this.continueText,
    this.models = const [],
    this.efforts = const [],
    this.options,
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

  /// Pictures the bot may show with `<img name="…">` in its text. A resident character's poses point at these by name.
  final List<ChatBotImage> images;

  /// Which picture to show while she sits on the screen, in the order she prefers.
  final List<ChatPetPose> poses;

  /// What `{{user}}` becomes when the user has not set a name. Null: `{{user}}` is left as written.
  final String? userName;

  // §8 (dock, novel mode, model choice, continue)
  /// How answers are shown by default: `chat` (bubbles) or `novel` (full-width prose). The user may switch per bot.
  final ChatView view;

  /// What "이어서 쓰기" sends after an answer cut off by its length limit. Null or empty: only the note shows.
  final String? continueText;

  /// The models and reasoning levels the user may pick from (§8.4). Empty when the server sent none.
  final List<String> models;
  final List<String> efforts;

  /// Estimated credits per message for each pick (§8.7, §9.1).
  final ChatBotOptions? options;

  /// The models to pick from: the priced list, else the plain list.
  List<String> get modelChoices {
    final priced = [for (final choice in options?.models ?? const <ChatChoice>[]) choice.id];
    return priced.isEmpty ? models : priced;
  }

  List<String> get effortChoices {
    final priced = [for (final choice in options?.efforts ?? const <ChatChoice>[]) choice.id];
    return priced.isEmpty ? efforts : priced;
  }

  /// Something to choose: the model and reasoning item shows (§8.7).
  bool get offersChoice => modelChoices.length > 1 || effortChoices.length > 1;
  String? get defaultModel => options?.defaultChoice?.model ?? modelChoices.firstOrNull;
  String? get defaultEffort => options?.defaultChoice?.effort ?? effortChoices.firstOrNull;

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
    final continueText = _string(map['continueText']);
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
      poses: [for (final item in map['poses'] is List ? map['poses'] as List : const []) ?ChatPetPose.parse(item)],
      userName: userName == null || userName.trim().isEmpty ? null : userName,
      view: ChatView.values.where((view) => view.name == map['view']).firstOrNull ?? ChatView.chat,
      continueText: continueText == null || continueText.trim().isEmpty ? null : continueText.characters.take(200).toString(),
      models: (_strings(map['models']) ?? const []).where((id) => id.isNotEmpty).toList(),
      efforts: (_strings(map['efforts']) ?? const []).where((id) => id.isNotEmpty).toList(),
      options: ChatBotOptions.parse(map['options']),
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
    'poses': [for (final pose in poses) pose.toJson()],
    'userName': ?userName,
    'view': view.name,
    'continueText': ?continueText,
    'models': models,
    'efforts': efforts,
    'options': ?options?.toJson(),
  };

  /// The start with this id, else the first (as the server picks).
  ChatStart? start(String? id) => starts.where((start) => start.id == id).firstOrNull ?? starts.firstOrNull;
  ChatBotImage? image(String name) => images.where((image) => image.name == name).firstOrNull;

  /// The picture for the first pose whose moment is happening, in the character's own order. Null when she listed none.
  Uri? poseImage(Set<String> moments) {
    final name = poses.where((pose) => moments.contains(pose.when)).firstOrNull?.image;
    return name == null ? null : image(name)?.link;
  }

  /// Her face for the first pose whose moment is happening: the pose's close-up, else the pose itself to be cropped.
  ({Uri url, bool closeUp})? poseFace(Set<String> moments) {
    final pose = poses.where((pose) => moments.contains(pose.when)).firstOrNull;
    if (pose == null) return null;
    if (pose.face case final face?) {
      if (image(face)?.link case final link?) return (url: link, closeUp: true);
    }
    final link = image(pose.image)?.link;
    return link == null ? null : (url: link, closeUp: false);
  }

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

/// One picture a resident character shows for a moment (`when`) the app can see.
class ChatPetPose {
  const ChatPetPose({required this.when, required this.image, this.face});
  final String when;
  final String image;

  /// One of her `images` drawn as a close-up of her face, for the round picture. Without it the pose is cropped to her face.
  final String? face;

  static ChatPetPose? parse(Object? json) {
    final map = _object(json);
    final when = _string(map?['when']), image = _string(map?['image']);
    final face = _string(map?['face']);
    if (when == null || when.isEmpty || image == null || image.isEmpty) return null;
    return ChatPetPose(when: when, image: image, face: face == null || face.isEmpty ? null : face);
  }

  Map<String, Object?> toJson() => {'when': when, 'image': image, 'face': ?face};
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

/// How a bot's answers are drawn (§8.3).
enum ChatView { chat, novel }

/// One model or reasoning level in `options`, with its estimated credits.
class ChatChoice {
  const ChatChoice({required this.id, this.cost});
  final String id;
  final int? cost;
  static ChatChoice? parse(Object? json) {
    final map = _object(json);
    final id = _string(map?['id']);
    return map == null || id == null ? null : ChatChoice(id: id, cost: _int(map['cost']));
  }

  Map<String, Object?> toJson() => {'id': id, 'cost': ?cost};
}

/// The pick a bot starts with, and its estimate.
class ChatDefaultChoice {
  const ChatDefaultChoice({required this.model, required this.effort, this.cost});
  final String model;
  final String effort;
  final int? cost;
  static ChatDefaultChoice? parse(Object? json) {
    final map = _object(json);
    final model = _string(map?['model']), effort = _string(map?['effort']);
    return map == null || model == null || effort == null ? null : ChatDefaultChoice(model: model, effort: effort, cost: _int(map['cost']));
  }

  Map<String, Object?> toJson() => {'model': model, 'effort': effort, 'cost': ?cost};
}

/// `options` of a bot in `/v1/bots` (§8.7, §9.1): each model and reasoning level with its estimated credits, the default
/// pair, and `costs[model][effort]` for every pair. A pair's value is read from `costs` only: it cannot be worked out from
/// the two lists.
class ChatBotOptions {
  const ChatBotOptions({this.models = const [], this.efforts = const [], this.defaultChoice, this.costs = const {}});
  final List<ChatChoice> models;
  final List<ChatChoice> efforts;
  final ChatDefaultChoice? defaultChoice;
  final Map<String, Map<String, int>> costs;

  static ChatBotOptions? parse(Object? json) {
    final map = _object(json);
    if (map == null) return null;
    // A pair whose value is not a whole number is left out (unknown), not the whole table.
    final table = <String, Map<String, int>>{};
    if (_object(map['costs']) case final raw?) {
      for (final MapEntry(key: model, value: row) in raw.entries) {
        final values = <String, int>{};
        for (final MapEntry(key: effort, value: value) in (_object(row) ?? const <String, Object?>{}).entries) {
          if (value is num && value >= 0 && value == value.roundToDouble()) values[effort] = value.toInt();
        }
        if (values.isNotEmpty) table[model] = values;
      }
    }
    return ChatBotOptions(
      models: [for (final item in map['models'] is List ? map['models'] as List : const []) ?ChatChoice.parse(item)],
      efforts: [for (final item in map['efforts'] is List ? map['efforts'] as List : const []) ?ChatChoice.parse(item)],
      defaultChoice: ChatDefaultChoice.parse(map['default']),
      costs: table,
    );
  }

  Map<String, Object?> toJson() => {
    'models': [for (final choice in models) choice.toJson()],
    'efforts': [for (final choice in efforts) choice.toJson()],
    'default': ?defaultChoice?.toJson(),
    'costs': costs,
  };

  /// Estimated credits for one message with this pair. Null when the table does not say (shown as unknown).
  int? cost({required String model, required String effort}) {
    if (costs[model]?[effort] case final value?) return value;
    final pick = defaultChoice;
    if (pick != null && pick.model == model && pick.effort == effort) return pick.cost;
    return null;
  }
}

/// Credits (§9.1, §10.1): 1 credit = $0.0001. `weekly` is this week's allowance, `weeklyLeft` what is left of it (it does
/// not carry over), `bonus` what coupons gave (spent after the week's credits, earliest-expiring first). `resetsAt` is when
/// the week starts again; `bonusExpiresAt` when the earliest bonus runs out (null without a bonus).
/// Reads the earlier daily shape too (`daily`, `dailyLeft`), so an older server still shows its numbers.
class ChatCredits {
  const ChatCredits({required this.weekly, required this.weeklyLeft, this.bonus = 0, this.resetsAt, this.bonusExpiresAt});
  final int weekly;
  final int weeklyLeft;
  final int bonus;
  final DateTime? resetsAt;
  final DateTime? bonusExpiresAt;

  static ChatCredits? parse(Object? json) {
    final map = _object(json);
    if (map == null) return null;
    int count(String key, [String? older]) => math.max(0, _int(map[key]) ?? (older == null ? null : _int(map[older])) ?? 0);
    return ChatCredits(
      weekly: count('weekly', 'daily'),
      weeklyLeft: count('weeklyLeft', 'dailyLeft'),
      bonus: count('bonus'),
      resetsAt: ChatDate.parse(map['resetsAt']),
      bonusExpiresAt: ChatDate.parse(map['bonusExpiresAt']),
    );
  }

  Map<String, Object?> toJson() => {
    'weekly': weekly,
    'weeklyLeft': weeklyLeft,
    'bonus': bonus,
    'resetsAt': ?(resetsAt == null ? null : ChatDate.format(resetsAt!)),
    'bonusExpiresAt': ?(bonusExpiresAt == null ? null : ChatDate.format(bonusExpiresAt!)),
  };

  /// What can be spent now: the week's credits first, then the bonus.
  int get left => weeklyLeft + bonus;

  @override
  bool operator ==(Object other) =>
      other is ChatCredits &&
      other.weekly == weekly &&
      other.weeklyLeft == weeklyLeft &&
      other.bonus == bonus &&
      other.resetsAt == resetsAt &&
      other.bonusExpiresAt == bonusExpiresAt;
  @override
  int get hashCode => Object.hash(weekly, weeklyLeft, bonus, resetsAt, bonusExpiresAt);
  @override
  String toString() => 'ChatCredits($weekly, $weeklyLeft, $bonus, $resetsAt, $bonusExpiresAt)';
}

/// ISO 8601 times on the wire (`2026-12-06T15:00:00Z`, fractions allowed).
abstract final class ChatDate {
  static final _shape = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})$');
  static DateTime? parse(Object? value) => value is String && _shape.hasMatch(value) ? DateTime.tryParse(value)?.toUtc() : null;
  static String format(DateTime date) {
    final text = date.toUtc().toIso8601String();
    return '${text.substring(0, 19)}Z';
  }
}

/// Model names as the app shows them (§8.4): `claude-sonnet-5-5` → "Sonnet 5.5" with a word for what it is good at.
/// An id that does not read that way is shown as it is.
abstract final class ChatModelName {
  static const _families = ['haiku', 'sonnet', 'opus'];
  static bool _number(String part) => int.tryParse(part) != null;

  static String name(String id) {
    final parts = id.split('-').where((part) => part.isNotEmpty).toList();
    if (parts.length < 3 || parts[0] != 'claude') return id;
    final family = parts.skip(1).where((part) => !_number(part)).firstOrNull;
    if (family == null || !_families.contains(family)) return id;
    final numbers = parts.where((part) => _number(part) && part.length <= 2).toList();
    if (numbers.isEmpty) return id;
    return '${family[0].toUpperCase()}${family.substring(1)} ${numbers.take(2).join('.')}';
  }

  /// 빠름 · 균형 · 정교, or null for a model the app does not know.
  static String? trait(String id) {
    for (final family in _families) {
      if (id.contains(family) && name(id) != id) return L10n.text('chat.model.$family');
    }
    return null;
  }

  static String full(String id) {
    final trait = ChatModelName.trait(id);
    return trait == null ? name(id) : '${name(id)} · $trait';
  }

  static String effort(String id) => const ['low', 'medium', 'high'].contains(id) ? L10n.text('chat.effort.$id') : id;
}

/// Novel mode's dialogue colouring (§8.3): text inside "…", “…”, 「…」 and 『…』 (the marks included) is dialogue, the rest
/// narration. Quotes nest; a closing mark with nothing open stays narration. A quote still open at the end is dialogue to
/// the end, so while an answer streams nothing already shown ever changes colour. A blank line ends any open quote.
abstract final class ChatNovel {
  static const _pairs = {'"': '"', '“': '”', '「': '」', '『': '』'};

  /// For each character (grapheme cluster, as Swift counts them): true inside a quote.
  static List<bool> flags(String text) {
    final stack = <String>[];
    final flags = <bool>[];
    String? previous;
    for (final ch in text.characters) {
      if (ch == '\n' && previous == '\n') stack.clear();
      if (stack.isNotEmpty && ch == _pairs[stack.last]) {
        flags.add(true);
        stack.removeLast();
      } else if (_pairs.containsKey(ch)) {
        stack.add(ch);
        flags.add(true);
      } else {
        flags.add(stack.isNotEmpty);
      }
      previous = ch;
    }
    return flags;
  }

  static List<({String text, bool dialogue})> segments(String text) {
    final out = <({String text, bool dialogue})>[];
    final marks = flags(text);
    var index = 0;
    final buffer = StringBuffer();
    bool? current;
    for (final ch in text.characters) {
      final dialogue = marks[index++];
      if (current != null && current != dialogue) {
        out.add((text: buffer.toString(), dialogue: current));
        buffer.clear();
      }
      current = dialogue;
      buffer.write(ch);
    }
    if (current != null) out.add((text: buffer.toString(), dialogue: current));
    return out;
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

/// Image Mode should search this for a character's task. The token changes every time, so the same tags are searched again.

class ChatHandoff {
  const ChatHandoff({required this.token, required this.threadID, required this.query});
  final int token;
  final String threadID;
  final String query;
}

/// Opens a conversation over the app. A new id presents it again.

class ChatPresentation {
  const ChatPresentation({required this.id, required this.threadID});
  final int id;
  final String threadID;
}

/// The capabilities this app has code for (§4, §11). A bot that needs any other asks for an update.
enum ChatCapability {
  exercise,
  images,
  videos,
  choices,

  /// §13: changes Image Mode's censor.
  censor,

  /// §13.2: the simpler censor tool, by preset.
  censorPreset,

  /// Locks the censor so the person cannot change it. A character still can.
  censorLock;

  /// The tool's name on the wire.
  String get wire => switch (this) {
    censorPreset => 'censor_preset',
    censorLock => 'censor_lock',
    _ => name,
  };

  /// Any censor tool: the picture's part tags, and a task that plays in the image viewer.
  bool get changesCensor => this == censor || this == censorPreset || this == censorLock;

  static ChatCapability? named(String wire) => values.where((value) => value.wire == wire).firstOrNull;

  static final known = {for (final value in values) value.wire};
}

/// §11.2: what this app tells the server it can do right now, with every chat request. `videos` only while video mode is
/// usable (Safe Mode off and a video website connected, as video mode itself decides); otherwise nothing, and the request is
/// what an older app sends.
abstract final class ChatSupports {
  static const videos = 'videos';

  /// §13: this app can change Image Mode's censor (Android since the censor's port).
  static const censor = 'censor';

  /// An exercise's own answers after Done or Skip are shown ([ChatExercise.replies]).
  static const replies = 'replies';
  static List<String> current({required bool safeMode, required int videoSites}) => [
    if (videoUsable(safeMode: safeMode, videoSites: videoSites)) videos,
    censor,
    replies,
  ];
  static bool videoUsable({required bool safeMode, required int videoSites}) => !safeMode && videoSites > 0;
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
  ChatBotList({required this.access, this.unlocked = false, this.tier = '', this.credits, this.notice, required this.bots});
  final ChatAccess access;

  /// This device entered a tier code that is still in the settings: unsafe (tester) bots are listed.
  final bool unlocked;

  /// The tier code's label (§8.5, §9.2), or "" without one.
  final String tier;

  /// This week's credits and the bonus (§9.1, §10.1). Null when the server sent none.
  final ChatCredits? credits;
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
      tier: _string(map['tier'])?.trim() ?? '',
      credits: ChatCredits.parse(map['credits']),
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
    'tier': tier,
    'credits': ?credits?.toJson(),
    'notice': ?notice?.toJson(),
    'bots': [for (final bot in bots) bot.toJson()],
  };
}

// MARK: - Conversation (kept on the device only)

/// A finished exercise: done or skipped, and the time spent or the drawings counted.
/// An exercise that ended and waits for the person's answer: Done or Skip was pressed and nothing has been sent since.
class ChatFinishReplies {
  const ChatFinishReplies({required this.tool, required this.completed, required this.replies});
  final String tool;
  final bool completed;
  final List<String> replies;

  @override
  bool operator ==(Object other) =>
      other is ChatFinishReplies && other.tool == tool && other.completed == completed && const ListEquality<String>().equals(other.replies, replies);

  @override
  int get hashCode => Object.hash(tool, completed, Object.hashAll(replies));
}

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
  ChatToolCall({String? id, required this.name, required Object? input, this.result, this.outcome, this.censor})
    : id = id ?? uuidString(),
      input = chatJson(input);
  final String id;
  final String name;

  /// The input exactly as the server sent it, so the same values go back in the history.
  final Object? input;
  String? result;

  /// `exercise` on this device: how it went (shown on the finished marker). Never sent.
  ChatExerciseOutcome? outcome;

  /// `censor` (§13) on this device: the settings before it, for the card's Undo. Never sent.
  ChatCensorRecord? censor;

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
      censor: ChatCensorRecord.parse(map['censor']),
    );
  }

  Map<String, Object?> toJson() => {'id': id, 'name': name, 'input': input, 'result': ?result, 'outcome': ?outcome?.toJson(), 'censor': ?censor?.toJson()};
  ChatToolCall copy() => ChatToolCall.parse(toJson())!;
}

enum ChatRole { user, assistant }

class ChatMessage {
  ChatMessage({
    String? id,
    required this.role,
    required this.text,
    List<ChatToolCall>? tools,
    this.results,
    this.stop,
    DateTime? date,
    this.start,
    this.note,
    this.cost,
  }) : id = id ?? uuidString(),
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

  /// Assistant only: the credits this answer cost (§9.1 `done.cost`).
  int? cost;

  /// Ended by its length limit (§8.6): "이어서 쓰기" may follow.
  bool get cut => stop == 'max_tokens';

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
      cost: _int(map['cost']),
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
    'cost': ?cost,
  };

  ChatMessage copy() => ChatMessage.parse(toJson())!;

  @override
  bool operator ==(Object other) => other is ChatMessage && _deep.equals(other.toJson(), toJson());
  @override
  int get hashCode => _deep.hash(toJson());
}

/// §12: what the server folded of a conversation, kept with it on this device. `through` is the id of the last message folded
/// into `text`; the messages after it are sent as they are, and the summary goes with them. The transcript is unchanged.
class ChatSummary {
  const ChatSummary({required this.text, required this.through});
  final String text;
  final String through;

  /// The longest text the server takes back (characters).
  static const maximumText = 6000;

  static ChatSummary? parse(Object? json) {
    final map = _object(json);
    final text = _string(map?['text']), through = _string(map?['through']);
    return text == null || through == null ? null : ChatSummary(text: text, through: through);
  }

  Map<String, Object?> toJson() => {'text': text, 'through': through};

  @override
  bool operator ==(Object other) => other is ChatSummary && other.text == text && other.through == through;
  @override
  int get hashCode => Object.hash(text, through);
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
  ChatWireRequest({
    required this.bot,
    required this.locale,
    this.start,
    this.user,
    this.model,
    this.effort,
    this.supports,
    this.summary,
    this.censorState,
    required this.messages,
  });
  final String bot;
  final String locale;

  /// §7.2: the chosen start's id, for a bot with starts.
  final String? start;

  /// §7.2: the user's name (at most 40 characters), when there is one.
  final String? user;

  /// §8.4: the model and reasoning level picked, when the user picked one.
  final String? model;
  final String? effort;

  /// §11.2: what this app can do now (`["videos"]`), or null (left out of the body).
  final List<String>? supports;

  /// §12: the summary of the messages before these, or null (left out of the body).
  final String? summary;

  /// §13.3: one line saying how the censor is set now, for a bot with a censor tool; null (left out) otherwise.
  final String? censorState;
  final List<ChatWireMessage> messages;

  static const maximumBytes = 64 * 1024;
  static const maximumUserText = 2000;
  static const maximumResultText = 600;
  static const maximumCensorState = 300;

  Map<String, Object?> toJson() => {
    'bot': bot,
    'locale': locale,
    'start': ?start,
    'user': ?user,
    'model': ?model,
    'effort': ?effort,
    'supports': ?supports,
    if (summary case final summary?) 'summary': {'text': summary},
    'censorState': ?censorState,
    'messages': [for (final message in messages) message.toJson()],
  };

  List<int> encode() => utf8.encode(jsonEncode(toJson()));

  /// The name as the server takes it: trimmed, at most 40 characters, null when empty.
  static String? userName(String? user) {
    final trimmed = user?.trim().characters.take(ChatUserName.maximumLength).toString();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  /// One stored message as the server takes it: assistant text with `{{user}}` filled in, user text and results cut to size.
  static ChatWireMessage wire(ChatMessage message, String? name) => switch (message.role) {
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

  /// The stored history as the server takes it. Oldest messages are dropped until the body fits, always starting on a
  /// user message with text (the server does the same with its own window); the start's opening message (§7.2) stays
  /// in front while nothing after it had to be dropped. Assistant text has `{{user}}` filled in. Null when nothing can
  /// be sent.
  static ChatWireRequest? make({
    required String bot,
    required String locale,
    String? start,
    String? user,
    String? model,
    String? effort,
    List<String> supports = const [],
    String? summary,
    String? censorState,
    required List<ChatMessage> history,
  }) {
    final censorLine = censorState?.characters.take(maximumCensorState).toString();
    final offered = supports.isEmpty ? null : supports;
    final name = userName(user);
    final told = summary == null || _trim(summary).isEmpty ? null : summary.characters.take(ChatSummary.maximumText).toString();
    ChatWireMessage wire(ChatMessage message) => ChatWireRequest.wire(message, name);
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
          model: model,
          effort: effort,
          supports: offered,
          summary: told,
          censorState: censorLine,
          messages: [opening, for (final message in history.skip(first)) wire(message)],
        );
        if (fits(request)) return request;
      }
      final messages = [for (final message in history.skip(first)) wire(message)];
      messages[0].results = null;
      final request = ChatWireRequest(
        bot: bot,
        locale: locale,
        start: start,
        user: name,
        model: model,
        effort: effort,
        supports: offered,
        summary: told,
        censorState: censorLine,
        messages: messages,
      );
      if (fits(request)) return request;
      first += 1;
    }
    return null;
  }
}

/// §12 `POST /v1/compact`: the earlier summary (if any) and the messages to fold into a new one.
class ChatCompactRequest {
  ChatCompactRequest({required this.bot, required this.locale, this.user, this.summary, required this.messages});
  final String bot;
  final String locale;
  final String? user;
  final String? summary;
  final List<ChatWireMessage> messages;

  Map<String, Object?> toJson() => {
    'bot': bot,
    'locale': locale,
    'user': ?user,
    if (summary case final summary?) 'summary': {'text': summary},
    'messages': [for (final message in messages) message.toJson()],
  };

  List<int> encode() => utf8.encode(jsonEncode(toJson()));

  /// Null when there is nothing to fold or the body would be too large (the conversation then just goes on trimmed).
  static ChatCompactRequest? make({required String bot, required String locale, String? user, String? summary, required List<ChatMessage> folded}) {
    if (folded.isEmpty) return null;
    final name = ChatWireRequest.userName(user);
    final request = ChatCompactRequest(
      bot: bot,
      locale: locale,
      user: name,
      summary: summary?.characters.take(ChatSummary.maximumText).toString(),
      messages: [for (final message in folded) ChatWireRequest.wire(message, name)],
    );
    return request.encode().length <= ChatWireRequest.maximumBytes ? request : null;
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
        final cost = _int(map?['cost']);
        final keep = _int(_object(map?['compact'])?['keep']);
        return ChatDoneEvent(
          stop: _string(map?['stop']),
          cost: cost == null ? null : math.max(0, cost),
          credits: ChatCredits.parse(map?['credits']),
          compact: keep != null && keep >= 1 ? keep : null,
        );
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

/// `cost`: the credits this answer took; `credits`: what is left after it (§9.1). `credits` may be null (the last known
/// numbers stay). `compact`: §12, the request was longer than the bot's window: fold all but this many of the newest
/// messages into the summary.
class ChatDoneEvent extends ChatEvent {
  const ChatDoneEvent({this.stop, this.cost, this.credits, this.compact});
  final String? stop;
  final int? cost;
  final ChatCredits? credits;
  final int? compact;
  @override
  bool operator ==(Object other) => other is ChatDoneEvent && other.stop == stop && other.cost == cost && other.credits == credits && other.compact == compact;
  @override
  int get hashCode => Object.hash(stop, cost, credits, compact);
  @override
  String toString() => 'done($stop, $cost, $credits, $compact)';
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
  /// 403 `code` from `/v1/redeem`: no such code.
  badCode,

  /// 403 `expired`: the coupon's date has passed.
  expired,

  /// 403 `used`: this device already used that coupon.
  used,

  /// 403 `code` from `/v1/chat`: a tester bot, and this device has not entered the code (or it was withdrawn).
  needsCode,

  /// 403 `closed`: the beta is closed for now.
  closed,

  /// 403 `full`: no more devices can join that tier, or the coupon has run out.
  full,

  /// 429 `rate`: too many wrong codes.
  rate,

  /// 401 `token`: this device must join again.
  token,

  /// 429 `credits` (§9.1): fewer credits left than this message is expected to cost.
  credits,

  /// 429 `budget`: this month's budget is used up.
  budget,

  /// 404 `bot`: the bot is gone.
  bot,

  /// 400 `request`: the conversation could not be read.
  request,

  /// 502 `upstream` or an `error` event: the reply could not be made.
  upstream,

  /// 404 `off` (§12, §15): the feature is not configured on the server now.
  off,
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
  static const credits = ChatError(ChatErrorKind.credits);
  static const expired = ChatError(ChatErrorKind.expired);
  static const used = ChatError(ChatErrorKind.used);
  static const budget = ChatError(ChatErrorKind.budget);
  static const bot = ChatError(ChatErrorKind.bot);
  static const request = ChatError(ChatErrorKind.request);
  static const upstream = ChatError(ChatErrorKind.upstream);
  static const off = ChatError(ChatErrorKind.off);
  static const offline = ChatError(ChatErrorKind.offline);
  static ChatError server(int status) => ChatError(ChatErrorKind.server, status);

  static ChatError from({String? code, required int status}) => switch (code) {
    'code' => badCode,
    'closed' => closed,
    'full' => full,
    'rate' => rate,
    'token' => token,
    'expired' => expired,
    'used' => used,
    'credits' || 'daily' => credits,
    'budget' => budget,
    'bot' => bot,
    'request' => request,
    'upstream' => upstream,
    'off' => off,
    _ => status == 401 ? token : server(status),
  };

  String get message => switch (kind) {
    ChatErrorKind.badCode => L10n.text('chat.error.code'),
    ChatErrorKind.server => L10n.text('chat.error.server', ['$status']),
    ChatErrorKind.off => L10n.text('assistant.error.off'),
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
