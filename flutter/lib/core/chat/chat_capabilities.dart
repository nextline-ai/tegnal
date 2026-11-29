import 'package:characters/characters.dart';
import 'package:collection/collection.dart';

import '../challenge/challenge_engine.dart';
import '../challenge/challenge_models.dart';
import '../support/l10n.dart';
import 'chat_models.dart';

// The tools a bot can call (`docs/features/chatbots.md` §4), read from their input. A tool whose input does not read is
// shown as nothing, like one this app does not know; it stays in the history either way.

Map<String, Object?>? _map(Object? value) => value is Map ? value.map((key, value) => MapEntry('$key', value)) : null;
List<String>? _strings(Object? value) => value is List && value.every((item) => item is String) ? value.cast<String>() : null;

/// `exercise`: one drawing exercise, played with Challenge Roulette's timer, counter and reference images — or, with
/// `media: "video"` (§11.2), reference videos found by `query` in video mode.
class ChatExercise {
  const ChatExercise({
    required this.title,
    required this.instruction,
    required this.tags,
    required this.goalKind,
    required this.goalValue,
    this.media,
    this.query,
  });
  final String title;
  final String instruction;
  final List<String> tags;

  /// `time` or `count`.
  final String goalKind;
  final int goalValue;

  /// Read from the first §11 builds' stored exercises only: `image` or `video` (then [query] is its references).
  final String? media;

  /// The video search for reference videos; null or empty: none.
  final String? query;

  String get videoQuery => query?.trim() ?? '';

  /// Reference videos come with it (a query) — §11.2 revised: tags and/or a query, either, both or neither.
  bool get hasVideos => videoQuery.isNotEmpty;

  /// Reference images come with it: tags, or neither tags nor a query (as before §11, the feed without tags).
  bool get hasImages => tags.isNotEmpty || !hasVideos;

  /// Null unless the input has the shape and limits §4 and §11 give (the server checks the same before sending it). Any
  /// atomic tag reads (§11.3); a video exercise needs a query.
  static ChatExercise? parse(Object? input) {
    final map = _map(input);
    final title = map?['title'], instruction = map?['instruction'], tags = _strings(map?['tags']), goal = _map(map?['goal']);
    final kind = goal?['kind'], value = goal?['value'];
    if (title is! String || instruction is! String || tags == null || kind is! String) return null;
    final whole = value is int ? value : (value is double && value == value.roundToDouble() ? value.toInt() : null);
    if (whole == null || title.trim().isEmpty || tags.length > 3 || !tags.every(ChatTags.atomic)) return null;
    switch (kind) {
      case 'time' when whole >= 10 && whole <= 3600:
      case 'count' when whole >= 1 && whole <= 100:
        break;
      default:
        return null;
    }
    final media = map?['media'], query = map?['query'];
    if ((media != null && media is! String) || (query != null && query is! String)) return null;
    final mediaText = media as String?, queryText = query as String?;
    switch (mediaText) {
      case null || 'image':
        break;
      case 'video' when ChatVideos.validQuery(queryText):
        break;
      default:
        return null;
    }
    if ((queryText?.trim().characters.length ?? 0) > ChatVideos.maximumQuery) return null;
    return ChatExercise(title: title, instruction: instruction, tags: tags, goalKind: kind, goalValue: whole, media: mediaText, query: queryText);
  }

  ChallengeGoalMode get kind => goalKind == 'count' ? ChallengeGoalMode.count : ChallengeGoalMode.time;

  /// The roulette's mission for this exercise, searching `tags` (the exercise's own, or fewer after [ChatTags.attempts]).
  ChallengeMission mission([List<String>? tags]) {
    final text = instruction.trim().isEmpty ? title : instruction;
    return ChallengeMission(
      selections: [ChallengeOption(text: title, tags: tags ?? this.tags)],
      kind: kind,
      goal: goalValue,
      text: text,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ChatExercise &&
      other.title == title &&
      other.instruction == instruction &&
      const ListEquality<String>().equals(other.tags, tags) &&
      other.goalKind == goalKind &&
      other.goalValue == goalValue &&
      other.media == media &&
      other.query == query;
  @override
  int get hashCode => Object.hash(title, instruction, Object.hashAll(tags), goalKind, goalValue, media, query);
}

/// `images`: a few pictures for the tags, inside the conversation.
class ChatImages {
  const ChatImages({required this.tags, required this.caption});
  final List<String> tags;
  final String caption;

  static ChatImages? parse(Object? input) {
    final map = _map(input);
    final tags = _strings(map?['tags']), caption = map?['caption'];
    if (tags == null || caption is! String || tags.isEmpty || tags.length > 3 || !tags.every(ChatTags.atomic)) return null;
    return ChatImages(tags: tags, caption: caption);
  }
}

/// `videos` (§11.2): a few videos for a search, inside the conversation, from video mode.
class ChatVideos {
  const ChatVideos({required this.query, required this.caption});
  final String query;
  final String caption;

  static const maximumQuery = 80;

  static ChatVideos? parse(Object? input) {
    final map = _map(input);
    final query = map?['query'], caption = map?['caption'];
    if (query is! String || caption is! String || !validQuery(query)) return null;
    return ChatVideos(query: query, caption: caption);
  }

  /// A search the server would send: 1–80 characters once trimmed.
  static bool validQuery(String? query) {
    final trimmed = query?.trim();
    return trimmed != null && trimmed.isNotEmpty && trimmed.characters.length <= maximumQuery;
  }

  @override
  bool operator ==(Object other) => other is ChatVideos && other.query == query && other.caption == caption;
  @override
  int get hashCode => Object.hash(query, caption);
}

/// `choices`: replies offered as buttons under the answer.
class ChatChoices {
  const ChatChoices(this.options);
  final List<String> options;

  static ChatChoices? parse(Object? input) {
    final options = _strings(_map(input)?['options']);
    if (options == null || options.length < 2 || options.length > 4) return null;
    if (!options.every((option) => option.trim().isNotEmpty && option.characters.length <= 80)) return null;
    return ChatChoices(options);
  }
}

abstract final class ChatTags {
  static final _space = RegExp(r'\s');

  /// The challenge's rule: no spaces, `:`, braces, or `-`/`~` in front, so a tag never changes the user's own filters. Since
  /// §11.3 this is the only rule: a tag need not be in the bot's list (an artist's name, say).
  static bool atomic(String tag) =>
      tag.isNotEmpty &&
      tag.characters.length <= 64 &&
      !_space.hasMatch(tag) &&
      !tag.contains(':') &&
      !tag.contains('{') &&
      !tag.contains('}') &&
      !tag.startsWith('-') &&
      !tag.startsWith('~');

  /// The searches to try in order when one finds nothing (§4): all tags, then one fewer from the end each time, down to none.
  static List<List<String>> attempts(List<String> tags) => [for (var count = tags.length; count >= 0; count--) tags.take(count).toList()];

  /// The first attempt `finds` says has images. A search that fails (null) is passed over like an empty one: a server that
  /// allows only two tags to a guest answers three with an error. When none has images, the full list, so the feed
  /// shows its own empty state or error.
  static Future<List<String>> firstWithResults(List<String> tags, Future<bool?> Function(List<String> attempt) finds) async {
    for (final attempt in attempts(tags)) {
      if (await finds(attempt) == true) return attempt;
    }
    return tags;
  }
}

/// How exercise goals and results read in the chat (never the roulette's wording): "5분", "1분 30초", "30초", "3장".
abstract final class ChatExerciseText {
  static String duration(int seconds) {
    final value = seconds < 0 ? 0 : seconds;
    final minutes = value ~/ 60, rest = value % 60;
    if (minutes == 0) return L10n.text('chat.duration.seconds', ['$rest']);
    if (rest == 0) return L10n.text('chat.duration.minutes', ['$minutes']);
    return L10n.text('chat.duration.minutesSeconds', ['$minutes', '$rest']);
  }

  static String count(int value) => L10n.text('chat.count', ['$value']);
  static String goal(ChatExercise exercise) => exercise.kind == ChallengeGoalMode.time ? duration(exercise.goalValue) : count(exercise.goalValue);

  /// The clock face: "4:05", or "1:02:03" past an hour.
  static String clock(int seconds) {
    final value = seconds < 0 ? 0 : seconds;
    final h = value ~/ 3600, m = value ~/ 60 % 60, s = value % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}';
  }

  /// The finished marker's line: "완료 · 4분 12초", "완료 · 3/5장", "건너뜀".
  static String summary(ChatExerciseOutcome outcome) {
    if (!outcome.completed) return L10n.text('chat.exercise.skippedShort');
    if (outcome.seconds case final seconds?) return L10n.text('chat.exercise.doneWith', [duration(seconds)]);
    if (outcome.count case final done?) {
      return L10n.text('chat.exercise.doneWith', [
        done == outcome.goal ? count(done) : L10n.text('chat.count.of', ['$done', '${outcome.goal}']),
      ]);
    }
    return L10n.text('chat.exercise.doneShort');
  }

  /// What the app tells the coach when the user talked on before the exercise ended. The words go to the server as the
  /// user's message, so the joiners that keep Korean words whole on screen are left out.
  static String note(ChatExerciseOutcome outcome) {
    String plain(String text) => text.replaceAll('⁠', '');
    if (!outcome.completed) return plain(L10n.text('chat.result.skipped'));
    final detail = outcome.seconds != null
        ? duration(outcome.seconds!)
        : outcome.count != null
        ? L10n.text('chat.count.of', ['${outcome.count}', '${outcome.goal}'])
        : '';
    return plain(detail.isEmpty ? L10n.text('chat.result.completed') : L10n.text('chat.result.completedWith', [detail]));
  }
}
