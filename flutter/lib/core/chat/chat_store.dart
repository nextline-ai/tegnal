import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';

import '../booru/booru_client.dart';
import '../booru/booru_store.dart';
import '../content/site_account.dart' show SiteAccount;
import '../support/l10n.dart';
import 'chat_capabilities.dart';
import 'chat_client.dart';
import 'chat_exercise_run.dart';
import 'chat_fixture.dart';
import 'chat_models.dart';

/// Small settings the chatbots keep on this device.
class ChatDiskState {
  ChatDiskState({this.noticeAccepted = false, this.sourceKind = 'servers', List<String>? serverIDs, this.folderID, this.starts, this.userNames})
    : serverIDs = serverIDs ?? [];

  /// The notice that conversation text goes to Anthropic was accepted.
  bool noticeAccepted;

  /// Where exercises look for reference images, as Challenge Roulette keeps it: `servers` or `folder`.
  String sourceKind;
  List<String> serverIDs;
  String? folderID;

  /// Per bot: the start chosen for the next conversation (§7.1).
  Map<String, String>? starts;

  /// Per bot: the user's own name for `{{user}}` (§7.7).
  Map<String, String>? userNames;

  static Map<String, String>? _strings(Object? value) => value is Map
      ? {
          for (final entry in value.entries)
            if (entry.value is String) '${entry.key}': entry.value as String,
        }
      : null;

  static ChatDiskState parse(Object? json) {
    if (json is! Map) return ChatDiskState();
    final servers = json['serverIDs'];
    return ChatDiskState(
      noticeAccepted: json['noticeAccepted'] == true,
      sourceKind: json['sourceKind'] is String ? json['sourceKind'] as String : 'servers',
      serverIDs: servers is List ? servers.whereType<String>().toList() : [],
      folderID: json['folderID'] is String ? json['folderID'] as String : null,
      starts: _strings(json['starts']),
      userNames: _strings(json['userNames']),
    );
  }

  Map<String, Object?> toJson() => {
    'noticeAccepted': noticeAccepted,
    'sourceKind': sourceKind,
    'serverIDs': serverIDs,
    'folderID': ?folderID,
    'starts': ?starts,
    'userNames': ?userNames,
  };
}

/// What the chatbots keep on this device, in the app's support folder under `Chat/`: the last bot list (so it shows
/// offline), one conversation per bot, and small settings. Never part of TEGNAL's backups or sync, and left out of the
/// system's backups (`backup_rules.xml`).
class ChatDisk {
  ChatDisk(this.directory);
  final Directory directory;

  /// Set at launch to the app's support folder; the chatbots' files go in its `Chat` folder.
  static Directory? supportDirectory;

  static ChatDisk get standard => ChatDisk(Directory('${(supportDirectory ?? Directory.systemTemp).path}/Chat'));

  File get _stateFile => File('${directory.path}/state.json');
  File get _botsFile => File('${directory.path}/bots.json');
  File _conversation(String botID) => File('${directory.path}/conversations/$botID.json');

  ChatDiskState state() => ChatDiskState.parse(_read(_stateFile));
  void saveState(ChatDiskState state) => _write(_stateFile, state.toJson());

  ChatBotList? bots() => ChatBotList.parse(_read(_botsFile));
  void saveBots(ChatBotList list) => _write(_botsFile, list.toJson());

  List<ChatMessage> conversation(String botID) {
    if (!ChatBot.validID(botID)) return [];
    final json = _read(_conversation(botID));
    return json is List ? [for (final item in json) ?ChatMessage.parse(item)] : [];
  }

  void saveConversation(List<ChatMessage> messages, String botID) {
    if (!ChatBot.validID(botID)) return;
    final file = _conversation(botID);
    if (messages.isEmpty) {
      try {
        if (file.existsSync()) file.deleteSync();
      } on FileSystemException {
        // Nothing to clear.
      }
    } else {
      _write(file, [for (final message in messages) message.toJson()]);
    }
  }

  Object? _read(File file) {
    try {
      return jsonDecode(file.readAsStringSync());
    } on Object {
      return null;
    }
  }

  void _write(File file, Object? value) {
    try {
      file.parent.createSync(recursive: true);
      final temporary = File('${file.path}.tmp');
      temporary.writeAsStringSync(jsonEncode(value), flush: true);
      temporary.renameSync(file.path);
    } on Object {
      // A full or unwritable disk keeps this launch's copy in memory only.
    }
  }
}

/// What the panel over a conversation shows.
typedef ChatPanelTarget = ({ChatMessage message, ChatToolCall tool, ChatExercise exercise});

/// The chatbots: registering this device, the invite code, the bot list, and each bot's conversation
/// (`docs/features/chatbots.md` §5), as `ChatStore.swift` has them.
class ChatStore extends ChangeNotifier {
  ChatStore({required this.client, required this.credentials, required this.disk, String Function()? locale}) : _locale = locale ?? (() => L10n.language) {
    registered = credentials.token != null;
    state = disk.state();
    final saved = disk.bots();
    list = saved;
    unlocked = saved?.unlocked ?? false;
    remaining = saved?.remaining;
  }

  final ChatClient client;
  final ChatCredentials credentials;
  final ChatDisk disk;
  final String Function() _locale;

  static ChatStore? _shared;

  /// The app's store, made the first time the chatbots open: the real server and secure storage, or the debug fixture
  /// (`TEGNAL_CHAT_FIXTURE`, [ChatFixture]).
  static ChatStore get shared =>
      _shared ??= ChatFixture.store() ?? ChatStore(client: ChatClient(), credentials: SecretChatCredentials(SiteAccount.store), disk: ChatDisk.standard);
  @visibleForTesting
  static set shared(ChatStore value) => _shared = value;

  /// The server gave this device a token (it registers itself, without a code).
  late bool registered;

  /// This device entered the invite code: the tester (unsafe) bots are listed.
  late bool unlocked;
  late ChatDiskState state;
  ChatBotList? list;

  /// The list shown is the saved one: the server could not be reached.
  bool offline = false;
  bool loadingList = false;
  ChatError? listError;

  /// The invite code is being checked.
  bool unlocking = false;
  ChatError? unlockError;

  /// Messages left today, from the last list or answer.
  int? remaining;

  final _conversations = <String, List<ChatMessage>>{};

  /// The bot whose answer is arriving.
  String? sendingBot;

  /// The answer as it arrives; joins the conversation when it is done.
  ChatMessage? streaming;
  final _failures = <String, ChatError>{};
  StreamSubscription<ChatEvent>? _subscription;

  int get lowThreshold => 5;
  int get dailyLimit => list?.dailyLimit ?? 0;
  bool get closed => list?.access == ChatAccess.closed;

  void _changed() => notifyListeners();

  // MARK: Registering and the invite code

  /// Registers this device without a code, once it has no token: everyone may use the safe bots (§5).
  Future<bool> register() async {
    if (registered) return true;
    try {
      _adopt(await client.redeem(device: credentials.device));
      return true;
    } on Object catch (error) {
      listError = error is ChatError ? error : ChatError.offline;
      offline = list != null;
      _changed();
      return false;
    }
  }

  /// The invite code: opens the tester bots on this device, then lists them.
  Future<bool> unlock(String code) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty || unlocking) return false;
    unlocking = true;
    unlockError = null;
    _changed();
    try {
      final answer = await client.redeem(device: credentials.device, code: trimmed);
      _adopt(answer);
      if (!answer.unlocked) {
        unlockError = ChatError.badCode;
        return false;
      }
    } on Object catch (error) {
      unlockError = error is ChatError ? error : ChatError.offline;
      return false;
    } finally {
      unlocking = false;
      _changed();
    }
    await refreshBots();
    return true;
  }

  /// The code is being edited: the last error no longer applies.
  void clearUnlockError() {
    if (unlockError == null) return;
    unlockError = null;
    _changed();
  }

  void _adopt(ChatRegistration answer) {
    credentials.token = answer.token;
    registered = true;
    if (answer.unlocked) unlocked = true;
  }

  /// The server no longer knows this device's token: the next request registers it again.
  void _forget() {
    credentials.token = null;
    registered = false;
  }

  void acceptNotice() {
    state.noticeAccepted = true;
    disk.saveState(state);
    _changed();
  }

  // MARK: Bots

  void _adoptList(ChatBotList fresh) {
    list = fresh;
    offline = false;
    listError = null;
    remaining = fresh.remaining;
    unlocked = fresh.unlocked;
    disk.saveBots(fresh);
  }

  Future<void> refreshBots() async {
    if (loadingList) return;
    loadingList = true;
    _changed();
    try {
      if (!await register()) return;
      final token = credentials.token;
      if (token == null) return;
      try {
        _adoptList(await client.bots(token: token));
      } on ChatError catch (error) {
        if (error != ChatError.token) rethrow;
        // Registered again at once, then listed with the new token.
        _forget();
        if (await register() && credentials.token != null) {
          try {
            _adoptList(await client.bots(token: credentials.token!));
          } on Object {
            // The list stays as it was.
          }
        }
      }
    } on Object catch (error) {
      offline = list != null;
      listError = error is ChatError ? error : ChatError.offline;
    } finally {
      loadingList = false;
      _changed();
    }
  }

  ChatBot? bot(String id) => list?.bots.where((bot) => bot.id == id).firstOrNull;

  // MARK: The conversation

  List<ChatMessage> messages(String botID) => _conversations[botID] ??= disk.conversation(botID);

  void _setMessages(List<ChatMessage> messages, String botID) {
    _conversations[botID] = messages;
    disk.saveConversation(messages, botID);
  }

  ChatError? failure(String botID) => _failures[botID];
  bool isSending(String botID) => sendingBot == botID;

  /// "새 대화": the conversation is cleared (an answer still arriving or an exercise running is stopped first), with the
  /// start chosen for the next one when given.
  void newConversation(String botID, {String? start}) {
    if (sendingBot == botID) cancel();
    if (run?.botID == botID) stopRun();
    _failures.remove(botID);
    if (start != null) setStart(start, botID: botID);
    _setMessages([], botID);
    _changed();
  }

  // MARK: Starts and the user's name (§7)

  /// The start this conversation uses: the one its first message opened with, else the one chosen for the next.
  ChatStart? startOf(ChatBot bot) {
    if (bot.starts.isEmpty) return null;
    final first = messages(bot.id).firstOrNull;
    if (first?.start case final id?) return bot.start(id);
    return bot.start(state.starts?[bot.id]);
  }

  void setStart(String id, {required String botID}) {
    state.starts = {...?state.starts, botID: id};
    disk.saveState(state);
    _changed();
  }

  /// The name the user set for this bot, else the bot's own default.
  String? userName(ChatBot bot) => customUserName(bot.id) ?? bot.userName;
  String? customUserName(String botID) {
    final name = state.userNames?[botID];
    return name == null || name.isEmpty ? null : name;
  }

  void setUserName(String name, {required String botID}) {
    final trimmed = name.trim().characters.take(ChatUserName.maximumLength).toString();
    final names = {...?state.userNames};
    if (trimmed.isEmpty) {
      names.remove(botID);
    } else {
      names[botID] = trimmed;
    }
    state.userNames = names;
    disk.saveState(state);
    _changed();
  }

  /// Text the bot's settings or answers show, with `{{user}}` filled in.
  String display(String text, ChatBot bot) => ChatUserName.apply(text, userName(bot));

  /// The results the next user message carries: one per tool of the assistant message it follows (§3.1).
  static List<String>? pendingResults(List<ChatMessage> messages) {
    final last = messages.lastOrNull;
    if (last == null || last.role != ChatRole.assistant || last.tools.isEmpty) return null;
    return [for (final tool in last.tools) tool.result ?? 'shown'];
  }

  /// Sends what the user wrote. Empty text is sent only when it carries tool results (an exercise finished). The first
  /// message to a bot with starts puts the chosen start's opening message in front of it (§7.1).
  void send(String text, {required String to, bool note = false}) {
    final botID = to;
    if (sendingBot != null || closed) return;
    final trimmed = text.trim().characters.take(ChatWireRequest.maximumUserText).toString();
    final messages = [...this.messages(botID)];
    if (messages.isEmpty) {
      final bot = this.bot(botID);
      final start = bot == null ? null : startOf(bot);
      if (start != null) messages.add(ChatMessage(role: ChatRole.assistant, text: start.message, start: start.id));
    }
    final results = pendingResults(messages);
    if (trimmed.isEmpty && results == null) return;
    messages.add(ChatMessage(role: ChatRole.user, text: trimmed, results: results, note: note ? true : null));
    _setMessages(messages, botID);
    _stream(botID);
  }

  /// Asks again after a failure; the last message is the user's, so the same history goes again.
  void retry(String botID) {
    if (sendingBot != null || messages(botID).lastOrNull?.role != ChatRole.user) return;
    _stream(botID);
  }

  /// After the invite code was entered for a tester bot's `needsCode`.
  void clearFailure(String botID) {
    _failures.remove(botID);
    _changed();
  }

  /// Stop: what arrived so far stays, without its tools.
  void cancel() {
    final subscription = _subscription, botID = sendingBot;
    if (subscription == null || botID == null) return;
    _subscription = null;
    unawaited(subscription.cancel());
    _finishStream(botID, cancelled: true);
  }

  /// A choice under an answer: it becomes that tool's result and the user's next message.
  void choose(String option, {required String tool, required String message, required String botID}) {
    if (sendingBot != null) return;
    _setResult(option, tool: tool, message: message, botID: botID);
    send(option, to: botID);
  }

  /// An exercise was completed or skipped. On the latest answer the coach is told through the tool's result right away.
  /// When the user talked on meanwhile, the tool was already answered (`shown`), so a short note says how it went.
  void finishExercise(ChatExerciseOutcome outcome, {required String tool, required String message, required String botID}) {
    _setResult(outcome.completed ? 'completed' : 'skipped', outcome: outcome, tool: tool, message: message, botID: botID);
    if (messages(botID).lastOrNull?.id == message) {
      send('', to: botID);
    } else {
      send(ChatExerciseText.note(outcome), to: botID, note: true);
    }
    _changed();
  }

  void _setResult(String result, {ChatExerciseOutcome? outcome, required String tool, required String message, required String botID}) {
    final messages = [...this.messages(botID)];
    final m = messages.indexWhere((value) => value.id == message);
    if (m < 0) return;
    final copy = messages[m].copy();
    final t = copy.tools.indexWhere((value) => value.id == tool);
    if (t < 0) return;
    copy.tools[t].result = result.characters.take(ChatWireRequest.maximumResultText).toString();
    if (outcome != null) copy.tools[t].outcome = outcome;
    messages[m] = copy;
    _setMessages(messages, botID);
  }

  // MARK: The running exercise

  /// The exercise running in a conversation, if any. One at a time.
  ChatExerciseRun? run;

  void begin(ChatExerciseRun run) {
    stopRun();
    // Views that show the clock listen to the run itself, so its ticks do not redraw every conversation.
    this.run = run;
    run.begin();
    _changed();
  }

  /// Exercises closed before they were started (this launch only; the tool goes back as `shown`).
  final dismissedExercises = <String>{};

  /// Per bot: an exercise raised from its marker in the transcript.
  final shownExercise = <String, String>{};

  /// Goes up each time the panel should rise to show its exercise in full.
  int panelRaise = 0;

  /// The exercise the panel over a conversation shows: the running one, else one raised from its marker, else the
  /// latest answer's exercise that was neither started, finished nor closed.
  ChatPanelTarget? panelExercise(String botID) {
    final messages = this.messages(botID);
    ChatPanelTarget? find(String toolID) {
      for (final message in messages.reversed) {
        for (final tool in message.tools) {
          if (tool.id != toolID) continue;
          final exercise = ChatExercise.parse(tool.input);
          if (exercise != null) return (message: message, tool: tool, exercise: exercise);
        }
      }
      return null;
    }

    final run = this.run;
    if (run != null && run.botID == botID) {
      if (find(run.toolID) case final found?) return found;
    }
    bool open(ChatToolCall tool) => tool.result == null && tool.outcome == null && !dismissedExercises.contains(tool.id);
    if (shownExercise[botID] case final id?) {
      if (find(id) case final found? when open(found.tool)) return found;
    }
    final last = messages.lastWhere(
      (message) => message.role == ChatRole.assistant,
      orElse: () => ChatMessage(role: ChatRole.user, text: ''),
    );
    if (last.role != ChatRole.assistant) return null;
    for (final tool in last.tools) {
      if (tool.name != ChatCapability.exercise.name || !open(tool)) continue;
      if (ChatExercise.parse(tool.input) case final exercise?) return (message: last, tool: tool, exercise: exercise);
    }
    return null;
  }

  /// The marker was tapped: the panel shows that exercise and rises.
  void showExercise(String toolID, {required String botID}) {
    dismissedExercises.remove(toolID);
    if (run?.toolID != toolID) shownExercise[botID] = toolID;
    panelRaise += 1;
    _changed();
  }

  /// The close button on an exercise not started yet.
  void dismissExercise(String toolID, {required String botID}) {
    dismissedExercises.add(toolID);
    if (shownExercise[botID] == toolID) shownExercise.remove(botID);
    _changed();
  }

  /// Start (or Do it again): the exercise runs on the roulette's session engine, with its reference images.
  bool startExercise(
    ChatExercise exercise, {
    required String tool,
    required String message,
    required String botID,
    required BooruStore booru,
    required BooruProviding source,
  }) {
    final ChatExerciseRun run;
    try {
      run = ChatExerciseRun(exercise: exercise, botID: botID, messageID: message, toolID: tool);
    } on Object {
      return false;
    }
    run.prepare(chat: this, booru: booru, source: source);
    shownExercise.remove(botID);
    begin(run);
    panelRaise += 1;
    _changed();
    return true;
  }

  /// Done or Skip on the running exercise.
  void finishRun({required bool completed}) {
    final run = this.run;
    if (run == null) return;
    final outcome = run.outcome(completed: completed);
    // Idle closes a picture viewer opened from the exercise, as it does for the roulette.
    run.controller.skip();
    stopRun();
    finishExercise(outcome, tool: run.toolID, message: run.messageID, botID: run.botID);
  }

  /// Stops the running exercise without a result (another one started, or the conversation was cleared).
  void stopRun() {
    final run = this.run;
    if (run == null) return;
    run.end();
    this.run = null;
    _changed();
  }

  // MARK: Streaming

  void _stream(String botID) {
    final token = credentials.token;
    if (token == null) {
      // Not registered (yet, or any more): register silently, then ask.
      _failures.remove(botID);
      sendingBot = botID;
      streaming = ChatMessage(role: ChatRole.assistant, text: '');
      _changed();
      () async {
        final ok = await register();
        sendingBot = null;
        streaming = null;
        if (ok && credentials.token != null) {
          _stream(botID);
        } else {
          _failures[botID] = listError ?? ChatError.offline;
          _changed();
        }
      }();
      return;
    }
    final bot = this.bot(botID);
    final start = bot == null ? null : startOf(bot)?.id;
    final user = bot == null ? null : userName(bot);
    final request = ChatWireRequest.make(bot: botID, locale: _locale(), start: start, user: user, history: messages(botID));
    if (request == null) {
      _failures[botID] = ChatError.request;
      _changed();
      return;
    }
    _failures.remove(botID);
    sendingBot = botID;
    streaming = ChatMessage(role: ChatRole.assistant, text: '');
    _changed();
    late final StreamSubscription<ChatEvent> subscription;
    subscription = client
        .chat(token: token, request: request)
        .listen(
          (event) {
            final answer = streaming;
            if (answer == null || !identical(_subscription, subscription)) return;
            switch (event) {
              case ChatTextEvent(:final delta):
                answer.text += delta;
              case ChatToolEvent(:final name, :final input):
                answer.tools.add(ChatToolCall(name: name, input: input));
              case ChatDoneEvent(:final remaining, :final stop):
                answer.stop = stop;
                if (remaining != null) this.remaining = remaining;
              case ChatErrorEvent():
                break;
            }
            _changed();
          },
          onError: (Object error) {
            if (!identical(_subscription, subscription)) return;
            _subscription = null;
            _finishStream(botID, failure: error is ChatError ? error : ChatError.upstream);
          },
          onDone: () {
            if (!identical(_subscription, subscription)) return;
            _subscription = null;
            _finishStream(botID);
          },
          cancelOnError: true,
        );
    _subscription = subscription;
  }

  void _finishStream(String botID, {ChatError? failure, bool cancelled = false}) {
    final answer = streaming;
    streaming = null;
    sendingBot = null;
    if (answer != null) {
      if (failure != null) {
        // The answer is dropped so the same question can be asked again.
        _failures[botID] = failure;
        if (failure == ChatError.daily) remaining = 0;
        if (failure == ChatError.token) _forget();
        if (failure == ChatError.needsCode) unlocked = false;
      } else if (!cancelled || answer.text.trim().isNotEmpty) {
        // What arrived before Stop stays, without its tools.
        if (cancelled) answer.tools = [];
        _setMessages([...messages(botID), answer], botID);
      }
    }
    _changed();
  }

  // MARK: Exercise image source

  void setSource({required String kind, required List<String> servers, String? folder}) {
    state
      ..sourceKind = kind
      ..serverIDs = servers
      ..folderID = folder;
    disk.saveState(state);
    _changed();
  }

  /// Waits until no answer is arriving (tests and fixtures).
  @visibleForTesting
  Future<void> idle() async {
    for (var i = 0; i < 400 && sendingBot != null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}
