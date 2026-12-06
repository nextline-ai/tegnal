import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:characters/characters.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../booru/booru_client.dart';
import '../booru/booru_store.dart';
import '../censor/censor_models.dart' show CensorModelStore;
import '../censor/censor_settings.dart' show CensorState;
import '../content/site_account.dart' show SiteAccount;
import '../support/l10n.dart';
import '../video/video_models.dart' show VideoProviding;
import '../support/swift_json.dart' show uuidString;
import 'chat_capabilities.dart';
import 'chat_client.dart';
import 'chat_exercise_run.dart';
import 'chat_fixture.dart';
import 'chat_markdown.dart' show ChatImageTags;
import 'chat_models.dart';
import '../usage/usage_ledger.dart';
import '../usage/usage_recorder.dart';

/// One conversation with a bot, as the chat list shows it (§8.1). Its messages are in their own file.
class ChatThread {
  ChatThread({String? id, required this.bot, this.botName, DateTime? created, DateTime? updated, this.count = 0, this.preview = '', this.previewMine = false})
    : id = id ?? uuidString(),
      created = created ?? DateTime.now(),
      updated = updated ?? created ?? DateTime.now();

  /// A UUID in upper case, as iOS writes it; its file name is the lower-case form.
  final String id;
  final String bot;

  /// The bot's name when the conversation was last written, for a bot no longer listed.
  String? botName;
  final DateTime created;
  DateTime updated;
  int count;

  /// The last line, plain (no pictures or Markdown marks), at most 160 characters.
  String preview;

  /// The last line is the user's.
  bool previewMine;

  /// §12: the earlier part of the conversation as the server summarised it, or null. Older files have none.
  ChatSummary? summary;

  static DateTime? _date(Object? value) => value is num ? DateTime.fromMicrosecondsSinceEpoch((value * 1e6).round()) : null;

  static ChatThread? parse(Object? json) {
    if (json is! Map) return null;
    final id = json['id'], bot = json['bot'];
    if (id is! String || bot is! String || !ChatDisk.validThreadID(id)) return null;
    final created = _date(json['created']) ?? DateTime.fromMillisecondsSinceEpoch(0);
    return ChatThread(
      id: id.toUpperCase(),
      bot: bot,
      botName: json['botName'] is String ? json['botName'] as String : null,
      created: created,
      updated: _date(json['updated']) ?? created,
      count: json['count'] is int ? json['count'] as int : 0,
      preview: json['preview'] is String ? json['preview'] as String : '',
      previewMine: json['previewMine'] == true,
    )..summary = ChatSummary.parse(json['summary']);
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'bot': bot,
    'botName': ?botName,
    'created': created.microsecondsSinceEpoch / 1e6,
    'updated': updated.microsecondsSinceEpoch / 1e6,
    'count': count,
    'preview': preview,
    'previewMine': previewMine,
    'summary': ?summary?.toJson(),
  };

  static final _marks = RegExp(r'[*_`#>]+');
  static final _space = RegExp(r'\s+');

  /// The list's line for these messages: the last one with something to read.
  static ({String text, bool mine}) previewOf(List<ChatMessage> messages) {
    for (final message in messages.reversed) {
      final plain = ChatImageTags.plain(message.text).replaceAll(_marks, '').trim().split(_space).where((word) => word.isNotEmpty).join(' ');
      if (plain.isNotEmpty) return (text: plain.characters.take(160).toString(), mine: message.role == ChatRole.user);
    }
    return (text: '', mine: false);
  }
}

/// Small settings the chatbots keep on this device.
class ChatDiskState {
  ChatDiskState({
    this.noticeAccepted = false,
    this.sourceKind = 'servers',
    List<String>? serverIDs,
    this.folderID,
    this.starts,
    this.userNames,
    this.defaultUserName,
    this.views,
    this.models,
    this.efforts,
  }) : serverIDs = serverIDs ?? [];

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

  /// The name used for every bot without its own (내 정보, §8.1).
  String? defaultUserName;

  /// Per bot: chat or novel, when the user switched it (§8.3).
  Map<String, String>? views;

  /// Per bot: the model and reasoning level picked (§8.4).
  Map<String, String>? models;
  Map<String, String>? efforts;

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
      defaultUserName: json['defaultUserName'] is String ? json['defaultUserName'] as String : null,
      views: _strings(json['views']),
      models: _strings(json['models']),
      efforts: _strings(json['efforts']),
    );
  }

  Map<String, Object?> toJson() => {
    'noticeAccepted': noticeAccepted,
    'sourceKind': sourceKind,
    'serverIDs': serverIDs,
    'folderID': ?folderID,
    'starts': ?starts,
    'userNames': ?userNames,
    'defaultUserName': ?defaultUserName,
    'views': ?views,
    'models': ?models,
    'efforts': ?efforts,
  };
}

/// What the chatbots keep on this device, in the app's support folder under `Chat/`: the last bot list (so it shows
/// offline), the conversations (`threads/index.json` and one `threads/<id>.json` per conversation), and small settings.
/// Never part of TEGNAL's backups or sync, and left out of the system's backups (`backup_rules.xml`). Before §8 each bot
/// had one conversation in `conversations/<bot>.json`; those move into the new store once, as that bot's first
/// conversation.
class ChatDisk {
  ChatDisk(this.directory);
  final Directory directory;

  /// Set at launch to the app's support folder; the chatbots' files go in its `Chat` folder.
  static Directory? supportDirectory;

  static ChatDisk get standard => ChatDisk(Directory('${(supportDirectory ?? Directory.systemTemp).path}/Chat'));

  File get _stateFile => File('${directory.path}/state.json');
  File get _botsFile => File('${directory.path}/bots.json');

  /// Before §8: one file per bot.
  Directory get legacyFolder => Directory('${directory.path}/conversations');
  Directory get _threadFolder => Directory('${directory.path}/threads');
  File get _indexFile => File('${_threadFolder.path}/index.json');
  File _threadFile(String id) => File('${_threadFolder.path}/${id.toLowerCase()}.json');

  static final _uuid = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
  static bool validThreadID(String id) => _uuid.hasMatch(id);

  ChatDiskState state() => ChatDiskState.parse(_read(_stateFile));
  void saveState(ChatDiskState state) => _write(_stateFile, state.toJson());

  ChatBotList? bots() => ChatBotList.parse(_read(_botsFile));
  void saveBots(ChatBotList list) => _write(_botsFile, list.toJson());

  List<ChatThread> threads() {
    final json = _read(_indexFile);
    return json is List ? [for (final item in json) ?ChatThread.parse(item)] : [];
  }

  void saveThreads(List<ChatThread> threads) => _write(_indexFile, [for (final thread in threads) thread.toJson()]);

  List<ChatMessage> messages(String thread) {
    if (!validThreadID(thread)) return [];
    final json = _read(_threadFile(thread));
    return json is List ? [for (final item in json) ?ChatMessage.parse(item)] : [];
  }

  void saveMessages(List<ChatMessage> messages, String thread) {
    if (!validThreadID(thread)) return;
    final file = _threadFile(thread);
    if (messages.isEmpty) {
      _delete(file);
    } else {
      _write(file, [for (final message in messages) message.toJson()]);
    }
  }

  /// The old one-per-bot file, for the migration and tests.
  List<ChatMessage> legacyConversation(String botID) {
    if (!ChatBot.validID(botID)) return [];
    final json = _read(File('${legacyFolder.path}/$botID.json'));
    return json is List ? [for (final item in json) ?ChatMessage.parse(item)] : [];
  }

  void saveLegacy(List<ChatMessage> messages, String botID) {
    if (!ChatBot.validID(botID)) return;
    _write(File('${legacyFolder.path}/$botID.json'), [for (final message in messages) message.toJson()]);
  }

  /// The id a bot's old conversation gets: the same every time, so a migration cut short never makes it twice. The first
  /// 16 bytes of SHA-256("tegnal.chat.legacy:" + bot), with the version 5 nibble and the RFC variant bits, as iOS makes it.
  static String legacyID(String botID) {
    final bytes = sha256.convert(utf8.encode('tegnal.chat.legacy:$botID')).bytes.sublist(0, 16);
    bytes[6] = (bytes[6] & 0x0F) | 0x50;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  /// Moves each `conversations/<bot>.json` into the thread store as that bot's conversation, then removes the old file
  /// (only once the new one and the index are written). Unreadable old files are left alone; empty ones are removed.
  void migrateLegacy(List<ChatThread> threads) {
    final List<File> files;
    try {
      files = legacyFolder.listSync().whereType<File>().where((file) => file.path.endsWith('.json')).toList()..sort((a, b) => a.path.compareTo(b.path));
    } on FileSystemException {
      return;
    }
    for (final file in files) {
      final name = file.uri.pathSegments.last;
      final botID = name.substring(0, name.length - '.json'.length);
      if (!ChatBot.validID(botID)) continue;
      final id = legacyID(botID);
      if (!threads.any((thread) => thread.id == id)) {
        final json = _read(file);
        if (json is! List) continue;
        final messages = [for (final item in json) ?ChatMessage.parse(item)];
        if (messages.isNotEmpty) {
          saveMessages(messages, id);
          if (this.messages(id).length != messages.length) continue;
          final preview = ChatThread.previewOf(messages);
          threads.add(
            ChatThread(
              id: id,
              bot: botID,
              created: messages.first.date,
              updated: messages.last.date,
              count: messages.length,
              preview: preview.text,
              previewMine: preview.mine,
            ),
          );
          saveThreads(threads);
        }
      }
      _delete(file);
    }
    try {
      if (legacyFolder.listSync().isEmpty) legacyFolder.deleteSync();
    } on FileSystemException {
      // Left for the next launch.
    }
  }

  void _delete(File file) {
    try {
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Nothing to clear.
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

/// The chatbots: registering this device, codes, the bot list, credits, and the conversations
/// (`docs/features/chatbots.md` §5, §8, §9), as `ChatStore.swift` has them. Conversations are keyed by their own id;
/// several may belong to one bot.
class ChatStore extends ChangeNotifier {
  ChatStore({required this.client, required this.credentials, required this.disk, String Function()? locale}) : _locale = locale ?? (() => L10n.language) {
    registered = credentials.token != null;
    state = disk.state();
    final saved = disk.bots();
    list = saved;
    unlocked = saved?.unlocked ?? false;
    credits = saved?.credits;
    final threads = disk.threads();
    disk.migrateLegacy(threads);
    // A conversation opened and left before its first message is not kept.
    final kept = threads.where((thread) => thread.count > 0).toList();
    if (kept.length != threads.length) disk.saveThreads(kept);
    this.threads = kept;
  }

  final ChatClient client;
  final ChatCredentials credentials;
  final ChatDisk disk;
  final String Function() _locale;

  /// §11.2: what the app can do right now, sent with every chat request ([ChatSupports]). Set by the chatbot area.
  List<String> Function() supports = () => const [];

  /// §13: makes a censor tool's (`censor`, `censor_preset`) change on this device; its result for the model and the record for the card. Set by the
  /// chat area; without it the tool's result says it could not be made.
  ({String result, ChatCensorRecord record})? Function(String tool, Object? input)? censor;

  /// §13.3: how the censor is set now, sent with requests to bots that have a censor tool.
  String? Function() censorState = () => null;

  /// The part tags of the window in use now, after a censor tool in this answer has been applied.
  List<String> Function() censorPartTags = () => const [];

  static ChatStore? _shared;

  /// The app's store, made the first time the chatbots open: the real server and secure storage, or the debug fixture
  /// (`TEGNAL_CHAT_FIXTURE`, [ChatFixture]).
  static ChatStore get shared {
    if (_shared case final store?) return store;
    final store = _shared =
        ChatFixture.store() ??
        ChatFixture.redeemHidden(ChatStore(client: ChatClient(), credentials: SecretChatCredentials(SiteAccount.store), disk: ChatDisk.standard));
    // Often first asked for while a screen is being built: the screens that follow [live] hear of it once that is done.
    scheduleMicrotask(() => live.value = store);
    return store;
  }

  @visibleForTesting
  static set shared(ChatStore value) => live.value = _shared = value;

  /// The app's store once it has been made, for screens that only follow a character's play (Image Mode, the viewer,
  /// the app's root) and should not make the store themselves.
  static final live = ValueNotifier<ChatStore?>(null);

  /// The server gave this device a token (it registers itself, without a code).
  late bool registered;

  /// This device entered a tier code: the tester (unsafe) bots are listed.
  late bool unlocked;
  late ChatDiskState state;
  ChatBotList? list;

  /// The list shown is the saved one: the server could not be reached.
  bool offline = false;
  bool loadingList = false;
  ChatError? listError;

  /// A code is being checked.
  bool redeeming = false;
  ChatError? redeemError;

  /// What the last code did (a tier change or a coupon), for the line under the field.
  ChatRegistration? redeemed;

  /// Credits now, from the last list, code or answer (§9.1).
  ChatCredits? credits;

  /// Every conversation, empty ones included (a new one waits for its first message).
  late List<ChatThread> threads;
  final _conversations = <String, List<ChatMessage>>{};

  /// The conversation whose answer is arriving.
  String? sendingThread;

  /// The answer as it arrives; joins the conversation when it is done.
  ChatMessage? streaming;
  final _failures = <String, ChatError>{};
  StreamSubscription<ChatEvent>? _subscription;

  bool get closed => list?.access == ChatAccess.closed;

  /// The tier's label, or "" (일반).
  String get tier => list?.tier ?? '';

  void _changed() => notifyListeners();

  // MARK: Registering and codes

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

  /// A tier code or a coupon (§9.2), then the list again (a tier may open bots, and credits change).
  Future<bool> redeem(String code) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty || redeeming) return false;
    redeeming = true;
    redeemError = null;
    redeemed = null;
    _changed();
    try {
      final answer = await client.redeem(device: credentials.device, code: trimmed);
      _adopt(answer);
      unlocked = answer.unlocked;
      redeemed = answer;
    } on Object catch (error) {
      redeemError = error is ChatError ? error : ChatError.offline;
      return false;
    } finally {
      redeeming = false;
      _changed();
    }
    await refreshBots();
    return true;
  }

  /// The code is being edited: the last result no longer applies.
  void clearRedeemResult() {
    if (redeemError == null && redeemed == null) return;
    redeemError = null;
    redeemed = null;
    _changed();
  }

  void _adopt(ChatRegistration answer) {
    credentials.token = answer.token;
    registered = true;
    if (answer.unlocked) unlocked = true;
    if (answer.credits case final fresh?) credits = fresh;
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
    unlocked = fresh.unlocked;
    if (fresh.credits case final value?) credits = value;
    disk.saveBots(fresh);
  }

  /// A refresh asked for while one runs (a code was entered meanwhile): the running one goes once more when done, so
  /// the list never stays as it was before the code.
  bool _refreshAgain = false;

  Future<void> refreshBots() async {
    if (loadingList) {
      _refreshAgain = true;
      return;
    }
    loadingList = true;
    _changed();
    try {
      do {
        _refreshAgain = false;
        await _loadList();
      } while (_refreshAgain);
    } finally {
      loadingList = false;
      _changed();
    }
  }

  Future<void> _loadList() async {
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
    }
  }

  ChatBot? bot(String id) => list?.bots.where((bot) => bot.id == id).firstOrNull;

  // MARK: Settings Assistant (§15)

  /// The Settings Assistant's answer to one request, charged to the chat credits. Registers this device first when it
  /// has no token, and once again when the server no longer knows it. The credits shown follow the answer; when there
  /// are not enough the list is read again, so the reset time and what is left are current.
  Future<ChatAssistAnswer> assist(ChatAssistRequest request) async {
    try {
      final answer = await _assistOnce(request);
      if (answer.credits case final fresh?) {
        credits = fresh;
        _changed();
      }
      return answer;
    } on ChatError catch (error) {
      if (error == ChatError.credits) await refreshBots();
      rethrow;
    }
  }

  Future<ChatAssistAnswer> _assistOnce(ChatAssistRequest request) async {
    if (!await register() || credentials.token == null) throw listError ?? ChatError.offline;
    try {
      return await client.assist(token: credentials.token!, request: request);
    } on ChatError catch (error) {
      if (error != ChatError.token) rethrow;
      _forget();
      if (!await register() || credentials.token == null) throw ChatError.token;
      return client.assist(token: credentials.token!, request: request);
    }
  }

  // MARK: Conversations (§8.1)

  /// The chat list: conversations with something in them, newest first.
  List<ChatThread> get recentThreads => threads.where((thread) => thread.count > 0).toList()..sort((a, b) => b.updated.compareTo(a.updated));
  List<ChatThread> threadsOf(String botID) => recentThreads.where((thread) => thread.bot == botID).toList();
  ChatThread? thread(String id) => threads.where((thread) => thread.id == id).firstOrNull;
  String? botIDOf(String thread) => this.thread(thread)?.bot;
  ChatBot? botOf(String thread) => switch (botIDOf(thread)) {
    final id? => bot(id),
    null => null,
  };

  /// A new, empty conversation with this bot; with a start chosen for it when given.
  String newThread(String botID, {String? start}) {
    if (start != null) setStart(start, botID: botID);
    // An empty one already waiting is reused rather than piling up.
    if (threads.where((thread) => thread.bot == botID && thread.count == 0).firstOrNull case final empty?) return empty.id;
    final thread = ChatThread(bot: botID, botName: bot(botID)?.name.text);
    threads.add(thread);
    disk.saveThreads(threads);
    _changed();
    return thread.id;
  }

  /// What a bot's card opens: its most recent conversation with something in it, else a new one (or the empty one
  /// already waiting).
  String threadToOpen(String botID) => threadsOf(botID).firstOrNull?.id ?? newThread(botID);

  /// Deletes a conversation for good (an answer still arriving or an exercise running in it is stopped first).
  void deleteThread(String id) {
    if (sendingThread == id) cancel();
    if (playThread == id) playThread = null;
    if (run?.threadID == id) stopRun(release: true);
    _waitingNotes.remove(id);
    _failures.remove(id);
    _conversations.remove(id);
    disk.saveMessages([], id);
    threads.removeWhere((thread) => thread.id == id);
    disk.saveThreads(threads);
    _changed();
  }

  List<ChatMessage> messages(String thread) => _conversations[thread] ??= disk.messages(thread);

  void _setMessages(List<ChatMessage> messages, String id) {
    _conversations[id] = messages;
    disk.saveMessages(messages, id);
    final thread = this.thread(id);
    if (thread == null) return;
    // §12: a summary whose last folded message is gone (deleted, or taken back) no longer matches the conversation.
    if (thread.summary case final summary? when !messages.any((m) => m.id == summary.through)) thread.summary = null;
    final preview = ChatThread.previewOf(messages);
    thread
      ..count = messages.length
      ..preview = preview.text
      ..previewMine = preview.mine
      ..updated = DateTime.now();
    if (bot(thread.bot)?.name.text case final name?) thread.botName = name;
    disk.saveThreads(threads);
  }

  ChatError? failure(String thread) => _failures[thread];
  bool isSending(String thread) => sendingThread == thread;

  // MARK: Starts and the user's name (§7)

  /// The start this conversation uses: the one its first message opened with, else the one chosen for the next.
  ChatStart? startOf(ChatBot bot, {String? thread}) {
    if (bot.starts.isEmpty) return null;
    if (thread != null) {
      if (messages(thread).firstOrNull?.start case final id?) return bot.start(id);
    }
    return bot.start(state.starts?[bot.id]);
  }

  void setStart(String id, {required String botID}) {
    state.starts = {...?state.starts, botID: id};
    disk.saveState(state);
    _changed();
  }

  /// The name the user set for this bot, else the one set for every bot, else the bot's own default.
  String? userName(ChatBot bot) => customUserName(bot.id) ?? defaultUserName ?? bot.userName;
  String? customUserName(String botID) {
    final name = state.userNames?[botID];
    return name == null || name.isEmpty ? null : name;
  }

  String? get defaultUserName {
    final name = state.defaultUserName;
    return name == null || name.isEmpty ? null : name;
  }

  static String _cleanName(String name) => name.trim().characters.take(ChatUserName.maximumLength).toString();

  void setUserName(String name, {required String botID}) {
    final trimmed = _cleanName(name);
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

  void setDefaultUserName(String name) {
    final trimmed = _cleanName(name);
    state.defaultUserName = trimmed.isEmpty ? null : trimmed;
    disk.saveState(state);
    _changed();
  }

  /// Text the bot's settings or answers show, with `{{user}}` filled in.
  String display(String text, ChatBot bot) => ChatUserName.apply(text, userName(bot));

  // MARK: View, model and credits (§8.3, §8.4, §9)

  ChatView viewOf(ChatBot bot) => ChatView.values.where((view) => view.name == state.views?[bot.id]).firstOrNull ?? bot.view;

  void setView(ChatView view, {required String botID}) {
    state.views = {...?state.views, botID: view.name};
    disk.saveState(state);
    _changed();
  }

  String? _offered(String? pick, List<String> choices) => pick != null && choices.contains(pick) ? pick : null;

  /// The pick for this bot: the remembered one while the bot still offers it, else the bot's default.
  ({String? model, String? effort}) choiceOf(ChatBot bot) => (
    model: _offered(state.models?[bot.id], bot.modelChoices) ?? bot.defaultModel,
    effort: _offered(state.efforts?[bot.id], bot.effortChoices) ?? bot.defaultEffort,
  );

  /// What the request carries: only a pick the user made and the bot still offers (else the server's default).
  ({String? model, String? effort}) requestChoiceOf(ChatBot bot) =>
      (model: _offered(state.models?[bot.id], bot.modelChoices), effort: _offered(state.efforts?[bot.id], bot.effortChoices));

  void setChoice({String? model, String? effort, required String botID}) {
    if (model != null) state.models = {...?state.models, botID: model};
    if (effort != null) state.efforts = {...?state.efforts, botID: effort};
    disk.saveState(state);
    _changed();
  }

  /// Average credits per message with the current pick (the server's estimate, §10.3).
  int? costOf(ChatBot bot) {
    final pick = choiceOf(bot);
    if (pick.model == null || pick.effort == null) return bot.options?.defaultChoice?.cost;
    return bot.options?.cost(model: pick.model!, effort: pick.effort!);
  }

  /// The cheapest other pick that the credits left still cover, when it is cheaper than the current one.
  ({String model, String effort, int cost})? cheaperChoiceOf(ChatBot bot) {
    final options = bot.options, current = costOf(bot), left = credits?.left;
    if (options == null || current == null || left == null) return null;
    ({String model, String effort, int cost})? best;
    for (final model in bot.modelChoices) {
      for (final effort in bot.effortChoices) {
        final value = options.cost(model: model, effort: effort);
        if (value == null || value >= current || value > left) continue;
        if (best == null || value < best.cost) best = (model: model, effort: effort, cost: value);
      }
    }
    return best;
  }

  // MARK: Sending

  /// The results the next user message carries: one per tool of the assistant message it follows (§3.1).
  static List<String>? pendingResults(List<ChatMessage> messages) {
    final last = messages.lastOrNull;
    if (last == null || last.role != ChatRole.assistant || last.tools.isEmpty) return null;
    return [for (final tool in last.tools) tool.result ?? 'shown'];
  }

  /// Sends what the user wrote. Empty text is sent only when it carries tool results (an exercise finished). The first
  /// message to a bot with starts puts the chosen start's opening message in front of it (§7.1).
  void send(String text, {required String thread, bool note = false}) {
    final botID = botIDOf(thread);
    if (sendingThread != null || closed || botID == null) return;
    var trimmed = text.trim().characters.take(ChatWireRequest.maximumUserText).toString();
    // An exercise that ended after the person talked on: its result goes as a line in front of what they say now.
    final waiting = _waitingNotes.remove(thread);
    if (waiting != null && !note) trimmed = trimmed.isEmpty ? waiting.note : '${waiting.note}\n$trimmed';
    final isNote = note || (waiting != null && trimmed == waiting.note);
    final messages = [...this.messages(thread)];
    if (messages.isEmpty) {
      final bot = this.bot(botID);
      final start = bot == null ? null : startOf(bot, thread: thread);
      if (start != null) messages.add(ChatMessage(role: ChatRole.assistant, text: start.message, start: start.id));
    }
    final results = pendingResults(messages);
    if (trimmed.isEmpty && results == null) return;
    messages.add(ChatMessage(role: ChatRole.user, text: trimmed, results: results, note: isNote ? true : null));
    _setMessages(messages, thread);
    if (!isNote) UsageRecorder.shared.add(UsageKind.messages, null);
    _stream(thread);
  }

  /// Asks again after a failure; the last message is the user's, so the same history goes again.
  void retry(String thread) {
    if (sendingThread != null || messages(thread).lastOrNull?.role != ChatRole.user) return;
    _stream(thread);
  }

  /// "다시 생성" (§8.2) is offered: the last message is an answer to something the user wrote, and neither that message
  /// nor the answer carries a finished exercise (its result would be lost).
  bool canRegenerate(String thread) {
    final messages = this.messages(thread);
    if (sendingThread != null || closed || messages.length < 2) return false;
    final last = messages.last;
    if (last.role != ChatRole.assistant || last.start != null) return false;
    final asked = messages[messages.length - 2];
    if (asked.role != ChatRole.user || asked.note == true || asked.text.trim().isEmpty) return false;
    if (asked.results?.any((result) => result == 'completed' || result == 'skipped') ?? false) return false;
    if (last.tools.any((tool) => tool.outcome != null || tool.result == 'completed' || tool.result == 'skipped')) return false;
    return true;
  }

  /// Removes the last answer and sends the same question again (it costs credits again).
  void regenerate(String thread) {
    if (!canRegenerate(thread)) return;
    final messages = [...this.messages(thread)];
    final removed = messages.removeLast();
    if (run?.messageID == removed.id) stopRun(release: true);
    _setMessages(messages, thread);
    _stream(thread);
  }

  /// The latest answer was cut by its length limit (§8.6): what "이어서 쓰기" would send, or "" when the bot set nothing
  /// (only the note shows). Null when there is nothing to continue.
  String? continuation(String thread) {
    final last = messages(thread).lastOrNull;
    final bot = botOf(thread);
    if (last == null || last.role != ChatRole.assistant || !last.cut || bot == null) return null;
    return bot.continueText ?? '';
  }

  void continueAnswer(String thread) {
    final text = continuation(thread);
    if (text == null || text.isEmpty) return;
    send(text, thread: thread);
  }

  /// After a code was entered for a tester bot's `needsCode`.
  void clearFailure(String thread) {
    _failures.remove(thread);
    _changed();
  }

  /// Stop: what arrived so far stays, without its tools.
  void cancel() {
    final subscription = _subscription, thread = sendingThread;
    if (subscription == null || thread == null) return;
    _subscription = null;
    unawaited(subscription.cancel());
    _finishStream(thread, cancelled: true);
  }

  /// A choice under an answer: it becomes that tool's result and the user's next message.
  void choose(String option, {required String tool, required String message, required String thread}) {
    if (sendingThread != null) return;
    _setResult(option, tool: tool, message: message, thread: thread);
    send(option, thread: thread);
  }

  /// An exercise was completed or skipped. Nothing is sent yet: the person picks an answer first ([finishReplies]), and
  /// the result goes with it. On the latest answer the result is the tool's; when the person talked on meanwhile, the
  /// tool was already answered (`shown`), so a short note in front of their answer says how it went.
  void finishExercise(ChatExerciseOutcome outcome, {required String tool, required String message, required String thread}) {
    _setResult(outcome.completed ? 'completed' : 'skipped', outcome: outcome, tool: tool, message: message, thread: thread);
    if (messages(thread).lastOrNull?.id != message) {
      _waitingNotes[thread] = (tool: tool, completed: outcome.completed, note: ChatExerciseText.note(outcome));
    }
    _changed();
  }

  /// Finished exercises the person talked over, by thread: the result goes as a note in front of their answer.
  final Map<String, ({String tool, bool completed, String note})> _waitingNotes = {};

  /// The answers to offer now in a conversation, after Done or Skip. Null while an answer is coming, or when nothing waits.
  ChatFinishReplies? finishReplies(String thread) {
    if (sendingThread == thread) return null;
    final messages = this.messages(thread);
    ChatExercise? exercise(String toolID) {
      for (final message in messages.reversed) {
        for (final tool in message.tools) {
          if (tool.id == toolID) return ChatExercise.parse(tool.input);
        }
      }
      return null;
    }

    final waiting = _waitingNotes[thread];
    if (waiting != null) {
      final replies = exercise(waiting.tool)?.replies(completed: waiting.completed) ?? ChatExerciseText.replies(completed: waiting.completed);
      return ChatFinishReplies(tool: waiting.tool, completed: waiting.completed, replies: replies);
    }
    final last = messages.lastOrNull;
    if (last == null || last.role != ChatRole.assistant) return null;
    final tool = last.tools.where((tool) => tool.name == ChatCapability.exercise.wire && tool.outcome != null).lastOrNull;
    final card = tool == null ? null : ChatExercise.parse(tool.input);
    if (tool == null || card == null) return null;
    final completed = tool.outcome!.completed;
    return ChatFinishReplies(
      tool: tool.id,
      completed: completed,
      replies: card.replies(completed: completed),
    );
  }

  /// One of the answers after Done or Skip: it goes with the exercise's result, without the joiners that keep Korean words
  /// whole on screen.
  void answerFinish(String reply, {required String thread}) {
    if (finishReplies(thread) == null) return;
    send(reply.replaceAll('\u2060', ''), thread: thread);
  }

  /// §13: the card's Undo put the settings back; the tool's result says so to the model.
  void undoCensor(String result, {required String tool, required String message, required String thread}) {
    _setResult(result, tool: tool, message: message, thread: thread, undone: true);
  }

  void _setResult(String result, {ChatExerciseOutcome? outcome, bool undone = false, required String tool, required String message, required String thread}) {
    final messages = [...this.messages(thread)];
    final m = messages.indexWhere((value) => value.id == message);
    if (m < 0) return;
    final copy = messages[m].copy();
    final t = copy.tools.indexWhere((value) => value.id == tool);
    if (t < 0) return;
    // §12: the folded part changed, so its summary is dropped (the next long answer compacts again).
    if (summaryOf(thread)?.through case final through?) {
      final last = messages.indexWhere((value) => value.id == through);
      if (last >= 0 && m <= last) _dropSummary(thread);
    }
    copy.tools[t].result = result.characters.take(ChatWireRequest.maximumResultText).toString();
    if (outcome != null) copy.tools[t].outcome = outcome;
    if (undone) copy.tools[t].censor?.undone = true;
    messages[m] = copy;
    _setMessages(messages, thread);
  }

  // MARK: The running exercise

  /// The exercise running in a conversation, if any. One at a time.
  ChatExerciseRun? run;

  /// Image Mode should search this. The token changes every time, so the same tags are searched again.
  ChatHandoff? handoff;

  /// Opens the conversation over the app. A new id presents it again.
  ChatPresentation? presentation;

  /// Switches the app to Image Mode's Explore. The app sets this once the store is made.
  void Function() playInImageMode = () {};

  void begin(ChatExerciseRun run) {
    stopRun();
    // Views that show the clock listen to the run itself, so its ticks do not redraw every conversation.
    this.run = run;
    run.begin();
    _changed();
  }

  /// The conversation whose character is sitting on the screen. A task in Image Mode puts her there, and she stays
  /// after the timer so the bubble can keep talking. Putting her away, or deleting that conversation, clears it.
  String? playThread;

  /// She leaves the screen and gives the censor back. A running task stays; the timer is the reason she is sitting there.
  void putPetAway() {
    if (run != null) return;
    playThread = null;
    final censor = CensorState.shared;
    if (censor != null && censor.locked) censor.release();
    _changed();
  }

  /// Opens the conversation. From the picture viewer, close it first and present a moment later.
  void present(String thread) {
    presentation = ChatPresentation(id: (presentation?.id ?? 0) + 1, threadID: thread);
    _changed();
  }

  /// Leaves the conversation for the pictures of the running task.
  void returnToPictures() {
    final run = this.run;
    if (run == null || !run.resident) return;
    presentation = null;
    handoff = ChatHandoff(token: (handoff?.token ?? 0) + 1, threadID: run.threadID, query: run.tags.join(' '));
    playInImageMode();
    _changed();
  }

  /// Exercises closed before they were started (this launch only; the tool goes back as `shown`).
  final dismissedExercises = <String>{};

  /// Per conversation: an exercise raised from its marker in the transcript.
  final shownExercise = <String, String>{};

  /// Goes up each time the panel should rise to show its exercise in full.
  int panelRaise = 0;

  /// The exercise the panel over a conversation shows: the running one, else one raised from its marker, else the
  /// latest answer's exercise that was neither started, finished nor closed.
  ChatPanelTarget? panelExercise(String thread) {
    final messages = this.messages(thread);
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
    if (run != null && run.threadID == thread) {
      // A task in Image Mode has no picture panel in the chat. Her bubble is the control.
      if (run.resident) return null;
      if (find(run.toolID) case final found?) return found;
    }
    bool open(ChatToolCall tool) => tool.result == null && tool.outcome == null && !dismissedExercises.contains(tool.id);
    if (shownExercise[thread] case final id?) {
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

  /// The marker was tapped: the panel shows that exercise and rises. A task already playing in Image Mode goes back there.
  void showExercise(String toolID, {required String thread}) {
    if (run?.toolID == toolID && run?.resident == true) return returnToPictures();
    dismissedExercises.remove(toolID);
    if (run?.toolID != toolID) shownExercise[thread] = toolID;
    panelRaise += 1;
    _changed();
  }

  /// The close button on an exercise not started yet.
  void dismissExercise(String toolID, {required String thread}) {
    dismissedExercises.add(toolID);
    if (shownExercise[thread] == toolID) shownExercise.remove(thread);
    _changed();
  }

  /// Start (or Do it again): the exercise runs on the roulette's session engine, with its reference images.
  bool startExercise(
    ChatExercise exercise, {
    required String tool,
    required String message,
    required String thread,
    required BooruStore booru,
    required BooruProviding source,
    VideoProviding? videos,
  }) {
    final ChatExerciseRun run;
    try {
      run = ChatExerciseRun(exercise: exercise, threadID: thread, messageID: message, toolID: tool);
    } on Object {
      return false;
    }
    if (_playsInViewer(exercise, thread: thread)) {
      _beginInViewer(run);
      return true;
    }
    // §11.2: `videos` is video mode's reader while video mode can be used now; null shows the quiet unavailable state.
    run.prepare(chat: this, booru: booru, source: source, videos: videos);
    shownExercise.remove(thread);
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
    finishExercise(outcome, tool: run.toolID, message: run.messageID, thread: run.threadID);
  }

  /// Stops the running exercise without a result (another one started, or the conversation was deleted).
  /// Deleting the conversation lets go of a censor it was holding, so the pictures are not stuck.
  void stopRun({bool release = false}) {
    final run = this.run;
    if (run == null) return;
    run.end();
    this.run = null;
    if (release && run.resident) CensorState.shared?.release();
    _changed();
  }

  /// A preset character plays a tagged task in Image Mode. A bot with only the detailed censor tool keeps the chat's
  /// own picture panel, so a drawing task is not pulled into the viewer.
  bool _playsInViewer(ChatExercise exercise, {required String thread}) =>
      exercise.tags.isNotEmpty && (botOf(thread)?.capabilities.contains(ChatCapability.censorPreset.wire) ?? false);

  bool _ownsCensor(String thread) => botOf(thread)?.capabilities.any((name) => ChatCapability.named(name)?.changesCensor == true) ?? false;

  /// The debug fixture's character starts the task of her last answer, as a real answer does (`TEGNAL_CHAT_PET`).
  void playForFixture(String thread) {
    final answer = messages(thread).where((message) => message.role == ChatRole.assistant).lastOrNull;
    final tool = answer?.tools.where((tool) => tool.name == ChatCapability.exercise.wire).lastOrNull;
    final exercise = tool == null ? null : ChatExercise.parse(tool.input);
    if (answer == null || tool == null || exercise == null) return;
    _beginInViewer(ChatExerciseRun(exercise: exercise, threadID: thread, messageID: answer.id, toolID: tool.id));
  }

  /// Starts the clock, takes the censor (turning it on), and asks Image Mode to search the task's tags.
  void _beginInViewer(ChatExerciseRun run) {
    run
      ..resident = true
      ..skipReferences();
    playThread = run.threadID;
    shownExercise.remove(run.threadID);
    begin(run);
    // She plays with the censor on: a window that is only chosen, with the censor off, covers nothing.
    ChatCensorTool.hold(canEnable: CensorModelStore.shared?.installed.isNotEmpty ?? false);
    presentation = null;
    handoff = ChatHandoff(token: (handoff?.token ?? 0) + 1, threadID: run.threadID, query: run.tags.join(' '));
    playInImageMode();
    _changed();
  }

  // MARK: Streaming

  void _stream(String thread) {
    final botID = botIDOf(thread);
    if (botID == null) return;
    final token = credentials.token;
    if (token == null) {
      // Not registered (yet, or any more): register silently, then ask.
      _failures.remove(thread);
      sendingThread = thread;
      streaming = ChatMessage(role: ChatRole.assistant, text: '');
      _changed();
      () async {
        final ok = await register();
        sendingThread = null;
        streaming = null;
        if (ok && credentials.token != null) {
          _stream(thread);
        } else {
          _failures[thread] = listError ?? ChatError.offline;
          _changed();
        }
      }();
      return;
    }
    final bot = this.bot(botID);
    final start = bot == null ? null : startOf(bot, thread: thread)?.id;
    final user = bot == null ? null : userName(bot);
    final pick = bot == null ? (model: null, effort: null) : requestChoiceOf(bot);
    // §12: with a summary, only the messages after it go, and the summary with them.
    final sent = ChatStore.sent(messages(thread), summaryOf(thread));
    final request = ChatWireRequest.make(
      bot: botID,
      locale: _locale(),
      start: start,
      user: user,
      model: pick.model,
      effort: pick.effort,
      supports: supports(),
      summary: sent.summary?.text,
      censorState: bot != null && bot.capabilities.any((name) => ChatCapability.named(name)?.changesCensor == true) ? censorState() : null,
      history: sent.history,
    );
    if (request == null) {
      _failures[thread] = ChatError.request;
      _changed();
      return;
    }
    _failures.remove(thread);
    sendingThread = thread;
    streaming = ChatMessage(role: ChatRole.assistant, text: '');
    _changed();
    int? keep;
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
              case ChatDoneEvent(:final stop, :final cost, :final credits, :final compact):
                answer
                  ..stop = stop
                  ..cost = cost;
                if (credits != null) this.credits = credits;
                keep = compact;
              case ChatErrorEvent():
                break;
            }
            _changed();
          },
          onError: (Object error) {
            if (!identical(_subscription, subscription)) return;
            _subscription = null;
            _finishStream(thread, failure: error is ChatError ? error : ChatError.upstream);
          },
          onDone: () {
            if (!identical(_subscription, subscription)) return;
            _subscription = null;
            _finishStream(thread);
            // §12: the server said the request was longer than the bot's window: fold the older part once, in the background.
            if (keep case final keep?) compact(thread, keep: keep);
          },
          cancelOnError: true,
        );
    _subscription = subscription;
  }

  // MARK: Compaction (§12)

  /// Conversations whose summary is being made.
  final Set<String> compacting = {};

  /// The conversation's summary while it still matches (its last folded message is there), else null.
  ChatSummary? summaryOf(String thread) {
    final summary = this.thread(thread)?.summary;
    if (summary == null || !messages(thread).any((m) => m.id == summary.through)) return null;
    return summary;
  }

  void _dropSummary(String thread) {
    final value = this.thread(thread);
    if (value == null || value.summary == null) return;
    value.summary = null;
    disk.saveThreads(threads);
  }

  /// What a request carries: with a summary that still matches, the messages after its last folded one; else all of them.
  static ({ChatSummary? summary, List<ChatMessage> history}) sent(List<ChatMessage> messages, ChatSummary? summary) {
    final last = summary == null ? -1 : messages.indexWhere((m) => m.id == summary.through);
    if (summary == null || last < 0) return (summary: null, history: messages);
    return (summary: summary, history: messages.sublist(last + 1));
  }

  /// What to fold: the messages after the current summary (all of them without one) except the newest `keep`, cut so the
  /// kept part starts on a user message with text (more are kept rather than fewer; fewer only when no such message is
  /// there). Null when nothing would be folded.
  static ({List<ChatMessage> folded, String through})? compactionPlan(List<ChatMessage> messages, {String? after, required int keep}) {
    final found = after == null ? -1 : messages.indexWhere((m) => m.id == after);
    final start = found < 0 ? 0 : found + 1;
    final cut = messages.length - math.max<int>(1, keep);
    if (cut <= start) return null;
    bool opensTurn(int i) => messages[i].role == ChatRole.user && messages[i].text.trim().isNotEmpty;
    var first = cut;
    while (first > start && !opensTurn(first)) {
      first -= 1;
    }
    if (first <= start) {
      first = cut;
      while (first < messages.length && !opensTurn(first)) {
        first += 1;
      }
      if (first >= messages.length) return null;
    }
    return (folded: messages.sublist(start, first), through: messages[first - 1].id);
  }

  /// Folds the older part into a new summary with `/v1/compact`. Quiet: any failure leaves things as they were (the next
  /// long answer tries again); the user may keep talking meanwhile, and the result is kept only if it still matches.
  void compact(String thread, {required int keep}) {
    final botID = botIDOf(thread);
    final token = credentials.token;
    if (compacting.contains(thread) || botID == null || token == null) return;
    final base = summaryOf(thread);
    final plan = compactionPlan(messages(thread), after: base?.through, keep: keep);
    if (plan == null) return;
    final bot = this.bot(botID);
    final request = ChatCompactRequest.make(bot: botID, locale: _locale(), user: bot == null ? null : userName(bot), summary: base?.text, folded: plan.folded);
    if (request == null) return;
    compacting.add(thread);
    () async {
      try {
        final result = await client.compact(token: token, request: request);
        if (result.credits case final credits?) {
          this.credits = credits;
          _changed();
        }
        keepSummary(
          ChatSummary(text: result.text, through: plan.through),
          over: base,
          thread: thread,
        );
      } on Object {
        // Quiet: the conversation goes on trimmed, and the next hint tries again.
      } finally {
        compacting.remove(thread);
      }
    }();
  }

  /// Stores a new summary unless the conversation moved on in a way that makes it wrong: its last folded message is gone,
  /// or the summary it was built on is not the current one any more.
  void keepSummary(ChatSummary summary, {ChatSummary? over, required String thread}) {
    final value = this.thread(thread);
    if (value == null || summaryOf(thread) != over || !messages(thread).any((m) => m.id == summary.through)) return;
    value.summary = summary;
    disk.saveThreads(threads);
    if (kDebugMode) debugPrint('chat: compacted thread ${thread.substring(0, 8)} through message ${summary.through.substring(0, 8)}');
  }

  /// The part tags to keep in this thread's pictures: only a bot with a censor tool, and only while a window is in use.
  List<String> _partTags(String thread) => _ownsCensor(thread) ? censorPartTags() : const [];

  List<String> _tagsOf(Object? input) {
    final tags = input is Map ? input['tags'] : null;
    return tags is List
        ? [
            for (final tag in tags)
              if (tag is String) tag,
          ]
        : const [];
  }

  void _finishStream(String thread, {ChatError? failure, bool cancelled = false}) {
    final answer = streaming;
    streaming = null;
    sendingThread = null;
    if (answer != null) {
      if (failure != null) {
        // The answer is dropped so the same question can be asked again.
        _failures[thread] = failure;
        if (failure == ChatError.token) _forget();
        if (failure == ChatError.needsCode) unlocked = false;
        // Not enough credits: the list says how many are left (it costs nothing).
        if (failure == ChatError.credits) unawaited(refreshBots());
      } else if (!cancelled || answer.text.trim().isNotEmpty) {
        // What arrived before Stop stays, without its tools.
        if (cancelled) answer.tools = [];
        // §13: a censor change is made once, as the answer is kept; its result is the settings after it.
        for (final tool in answer.tools) {
          if (ChatCapability.named(tool.name)?.changesCensor != true) continue;
          final made = censor?.call(tool.name, tool.input);
          tool.result = (made?.result ?? 'Not changed: this app could not read the change.').characters.take(ChatWireRequest.maximumResultText).toString();
          tool.censor = made?.record;
        }
        // A window's part has to be in the picture, or Keep mosaics the whole frame. Tags the answer added stay after it.
        final part = _partTags(thread);
        if (part.isNotEmpty) {
          if (run?.threadID == thread) run!.useTags(ChatTags.withPart(part, run!.tags));
          for (final tool in answer.tools) {
            if (tool.name != ChatCapability.exercise.wire && tool.name != ChatCapability.images.wire) continue;
            final input = tool.input;
            if (input is! Map) continue;
            final extras = _tagsOf(input);
            if (extras.isEmpty && tool.name == ChatCapability.exercise.wire) continue;
            input['tags'] = ChatTags.withPart(part, extras);
          }
        }
        _setMessages([...messages(thread), answer], thread);
        // A character who holds the censor starts the task herself: Image Mode opens on her tags, the timer runs, and
        // the chat's own picture panel is not the place the pictures are seen.
        final tool = answer.tools.where((tool) => tool.name == ChatCapability.exercise.wire).lastOrNull;
        final exercise = tool == null ? null : ChatExercise.parse(tool.input);
        if (tool != null && exercise != null && _playsInViewer(exercise, thread: thread)) {
          try {
            _beginInViewer(ChatExerciseRun(exercise: exercise, threadID: thread, messageID: answer.id, toolID: tool.id));
          } on Object {
            // An exercise the session engine cannot run stays a card.
          }
        }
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
    for (var i = 0; i < 400 && (sendingThread != null || loadingList || compacting.isNotEmpty); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}
