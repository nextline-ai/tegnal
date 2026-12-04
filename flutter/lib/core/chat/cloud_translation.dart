import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../content/site_account.dart' show SecretStore, SiteAccount;
import '../support/l10n.dart';
import 'chat_client.dart';
import 'chat_models.dart' show ChatDate, ChatError;

// AI translation through the chat server (docs/features/cloud-translation.md, `CloudTranslation.swift` on iOS). The page
// is read on the device; only its lines go to the server, which answers from the translations other readers already made
// or asks Claude, and counts pages a week. With the reader's own Anthropic API key the request goes from this device to
// Anthropic instead, and the key stays in the device's secure storage.

/// This device's translation pages for the week.
class CloudTranslationPages {
  const CloudTranslationPages({required this.weekly, required this.weeklyLeft, this.resetsAt, this.unlimitedUntil});
  final int weekly;
  final int weeklyLeft;

  /// When the week's pages come back (Monday 00:00 KST).
  final DateTime? resetsAt;

  /// Until then pages are not limited (a time-boxed offer); null when there is none.
  final DateTime? unlimitedUntil;

  bool isUnlimited([DateTime? now]) => unlimitedUntil?.isAfter(now ?? DateTime.now()) ?? false;

  static CloudTranslationPages? parse(Object? raw) {
    if (raw is! Map || raw['weekly'] is! num || raw['weeklyLeft'] is! num) return null;
    return CloudTranslationPages(
      weekly: (raw['weekly'] as num).toInt(),
      weeklyLeft: (raw['weeklyLeft'] as num).toInt(),
      resetsAt: ChatDate.parse(raw['resetsAt']),
      unlimitedUntil: ChatDate.parse(raw['unlimitedUntil']),
    );
  }
}

/// `miss`: only a shared translation was asked for (translation turned on by itself) and the page has none.
enum CloudTranslationFailure { pagesUsedUp, budget, refused, blocked, off, offline, server, ownKey, miss }

/// What a reader reports about a translated page (the small button at the top). Enough "inaccurate" reports from
/// different devices have the server translate the page again with a better model.
enum CloudTranslationReport {
  inaccurate,
  misread,
  other;

  String get title => switch (this) {
    inaccurate => L10n.text('The Translation Is Wrong'),
    misread => L10n.text('The Original Was Misread'),
    other => L10n.text('Something Else'),
  };
}

class CloudTranslationError implements Exception {
  const CloudTranslationError(this.kind, {this.resetsAt, this.detail});
  final CloudTranslationFailure kind;
  final DateTime? resetsAt;
  final String? detail;

  /// After these the on-device translation may still translate the page.
  bool get allowsDeviceFallback => kind != CloudTranslationFailure.server && kind != CloudTranslationFailure.ownKey && kind != CloudTranslationFailure.miss;

  /// For the rest of the work (or week) the server is not asked again: these do not change page to page.
  bool get lasts =>
      kind == CloudTranslationFailure.pagesUsedUp ||
      kind == CloudTranslationFailure.budget ||
      kind == CloudTranslationFailure.blocked ||
      kind == CloudTranslationFailure.off;

  String get message => switch (kind) {
    CloudTranslationFailure.pagesUsedUp => L10n.text("This week's AI translation pages are used up."),
    CloudTranslationFailure.budget => L10n.text("AI translation has reached this month's limit. Standard translation still works."),
    CloudTranslationFailure.refused => L10n.text('AI translation declined this page.'),
    CloudTranslationFailure.blocked => L10n.text('AI translation is not available for this work.'),
    CloudTranslationFailure.off => L10n.text('AI translation is not available right now.'),
    CloudTranslationFailure.offline => L10n.text('AI translation needs an internet connection.'),
    CloudTranslationFailure.server => L10n.text('AI translation couldn’t translate this page. Tap Retry Translation to try again.'),
    CloudTranslationFailure.ownKey => L10n.text('Your API key couldn’t be used: %@', [detail ?? '']),
    CloudTranslationFailure.miss => L10n.text('No one has translated this page yet.'),
  };

  @override
  String toString() => message;

  @override
  bool operator ==(Object other) => other is CloudTranslationError && other.kind == kind && other.resetsAt == resetsAt && other.detail == detail;
  @override
  int get hashCode => Object.hash(kind, resetsAt, detail);
}

/// One page to translate.
class CloudTranslationRequest {
  const CloudTranslationRequest({
    required this.lines,
    required this.target,
    this.source,
    this.work,
    this.page,
    this.tags = const [],
    this.context = const [],
    this.effects = false,
    this.cacheOnly = false,
  });
  final List<String> lines;

  /// Target language code, such as "ko".
  final String target;

  /// The work's language tag or code; null when unknown.
  final String? source;

  /// Comics works share one numbering across sites, so a page translated for one reader serves the next.
  final int? work;
  final int? page;
  final List<String> tags;

  /// The previous pages' lines and translations, for names and tone.
  final List<(String, String)> context;

  /// The reader has sound effects translated too ("keep sound effects" off); otherwise the model leaves them as drawn.
  final bool effects;

  /// Only a shared translation (translation turned on by itself): a page no one translated is left as it is.
  final bool cacheOnly;

  /// Lines left as drawn (sound effects, empty) tell the model nothing about names or tone.
  List<(String, String)> get _usefulContext => [
    for (final (source, translation) in context)
      if (translation.isNotEmpty && translation != source) (source, translation),
  ];

  Map<String, Object?> toJson({required bool own}) => {
    'lines': lines,
    'target': target,
    'own': own,
    'tags': tags.take(300).toList(),
    'context': [
      for (final (source, translation) in _usefulContext.length > 40 ? _usefulContext.sublist(_usefulContext.length - 40) : _usefulContext)
        {'source': _cut(source, 600), 'translation': _cut(translation, 1200)},
    ],
    if (source != null && RegExp(r'^[A-Za-z][A-Za-z -]{1,40}$').hasMatch(source!)) 'source': source,
    if (work != null && work! > 0) 'work': work,
    if (page != null && page! >= 0) 'page': page,
    if (effects) 'effects': true,
    if (cacheOnly) 'cacheOnly': true,
  };

  static String _cut(String text, int limit) => text.length <= limit ? text : text.substring(0, limit);
}

/// The reader's own Anthropic API key and workspace id, in the device's secure storage only.
class CloudTranslationKey {
  CloudTranslationKey(this.store);
  final SecretStore store;

  String? get apiKey => _read('translation.apiKey');
  set apiKey(String? value) => store.write('translation.apiKey', _clean(value));
  String? get workspace => _read('translation.workspace');
  set workspace(String? value) => store.write('translation.workspace', _clean(value));
  bool get isSet => apiKey != null;

  String? _read(String name) {
    final value = store.read(name);
    return value == null || value.isEmpty ? null : value;
  }

  static String? _clean(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}

class CloudTranslationStatus {
  const CloudTranslationStatus({required this.enabled, this.tier = '', this.pages});
  final bool enabled;
  final String tier;
  final CloudTranslationPages? pages;
}

/// What the server did with a report: the page's new shared translation when it translated it again, and whether this
/// week's pages were used up so it couldn't.
typedef CloudTranslationReportAnswer = ({List<String>? translations, bool pagesUsedUp});

/// The app's AI translation service: registers the device with the chat server when needed, keeps the week's pages, and
/// translates pages through the server or with the reader's own key.
class CloudTranslator extends ChangeNotifier {
  CloudTranslator({ChatClient? chat, ChatCredentials? credentials, CloudTranslationKey? key, Uri? anthropic})
    : chat = chat ?? ChatClient(),
      credentials = credentials ?? SecretChatCredentials(SiteAccount.store),
      key = key ?? CloudTranslationKey(SiteAccount.store),
      anthropic = anthropic ?? Uri.parse('https://api.anthropic.com/v1/messages');

  static CloudTranslator? _shared;
  static CloudTranslator get shared => _shared ??= CloudTranslator();
  @visibleForTesting
  static set shared(CloudTranslator value) => _shared = value;

  /// Whether the reader agreed to send page text to the server (asked once, before AI translation first runs).
  static const consentKey = 'translation.cloudConsent';

  final ChatClient chat;
  final ChatCredentials credentials;
  final CloudTranslationKey key;
  final Uri anthropic;

  CloudTranslationStatus? status;
  CloudTranslationPages? get pages => status?.pages;
  bool get usesOwnKey => key.isSet;

  Future<String> _token() async {
    if (credentials.token case final token?) return token;
    try {
      final answer = await chat.redeem(device: credentials.device, code: null);
      credentials.token = answer.token;
      return answer.token;
    } on ChatError catch (error) {
      throw CloudTranslationError(error == ChatError.offline ? CloudTranslationFailure.offline : CloudTranslationFailure.off);
    }
  }

  Future<(int, Object?)> _call(String method, String path, {Object? body}) async {
    Future<(int, Object?)> once(String token) async {
      final (int status, List<int> data) result;
      try {
        result = await chat.transport.data(
          ChatHttpRequest(
            method: method,
            url: chat.base.resolve(path),
            headers: {
              'X-Tegnal-Client': ChatClient.clientTag,
              'Authorization': 'Bearer $token',
              'Accept': 'application/json',
              if (body != null) 'Content-Type': 'application/json',
            },
            body: body == null ? null : utf8.encode(jsonEncode(body)),
            timeout: const Duration(seconds: 60),
          ),
        );
      } on Object {
        throw const CloudTranslationError(CloudTranslationFailure.offline);
      }
      final (status, data) = result;
      Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(data));
      } on FormatException {
        decoded = null;
      }
      return (status, decoded);
    }

    var answer = await once(await _token());
    if (answer.$1 == 401) {
      // A token the server no longer knows is replaced once.
      credentials.token = null;
      answer = await once(await _token());
      if (answer.$1 == 401) throw const CloudTranslationError(CloudTranslationFailure.off);
    }
    return answer;
  }

  Future<void> refresh() async {
    try {
      final (status, body) = await _call('GET', 'v1/translation');
      if (status != 200 || body is! Map) return;
      this.status = CloudTranslationStatus(
        enabled: body['enabled'] == true,
        tier: body['tier'] is String ? body['tier'] as String : '',
        pages: CloudTranslationPages.parse(body['pages']),
      );
      notifyListeners();
    } on CloudTranslationError {
      // Shown as unknown; translating says what is wrong.
    }
  }

  Future<List<String>> translate(CloudTranslationRequest page) async => (await translated(page)).lines;

  /// A page's translations and, when they are a shared translation, its id (a reader reports the page by it). A page
  /// translated with the reader's own key has none.
  Future<({List<String> lines, String? id})> translated(CloudTranslationRequest page) async {
    final ownKey = key.apiKey;
    final (status, body) = await _call('POST', 'v1/translate', body: page.toJson(own: ownKey != null));
    final map = body is Map ? body : const {};
    final pages = CloudTranslationPages.parse(map['pages']);
    if (pages != null) {
      this.status = CloudTranslationStatus(enabled: true, tier: this.status?.tier ?? '', pages: pages);
      notifyListeners();
    }
    if (status != 200) throw error(map['error'] is String ? map['error'] as String : null, pages);
    if (map['translations'] case final List list when list.every((item) => item is String)) {
      return (lines: list.cast<String>(), id: map['id'] is String ? map['id'] as String : null);
    }
    if (map['request'] case final Map request when ownKey != null) {
      return (lines: await _sendOwn(request, ownKey, page), id: null);
    }
    throw const CloudTranslationError(CloudTranslationFailure.server);
  }

  /// How many pages of a work others already translated for this reader (0 when anything goes wrong). Translation turns
  /// on by itself when some are.
  Future<int> sharedPages({required int work, required String target, String? source, bool effects = false}) async {
    try {
      final query = Uri(
        queryParameters: {
          'work': '$work',
          'target': target,
          if (source != null && RegExp(r'^[A-Za-z][A-Za-z -]{1,40}$').hasMatch(source)) 'source': source,
          if (effects) 'effects': '1',
        },
      ).query;
      final (status, body) = await _call('GET', 'v1/translation/work?$query');
      return status == 200 && body is Map && body['cached'] is num ? (body['cached'] as num).toInt() : 0;
    } on CloudTranslationError {
      return 0;
    }
  }

  /// Reports a shared page (`id` from its translate answer). The server may translate it again at once (a few times a
  /// page with the usual model, on the reader's pages, then once with a better one): its new translation, else null.
  Future<CloudTranslationReportAnswer> report(String id, CloudTranslationReport kind) async {
    final (status, body) = await _call('POST', 'v1/translate/report', body: {'id': id, 'kind': kind.name});
    if (status != 200) throw const CloudTranslationError(CloudTranslationFailure.server);
    final map = body is Map ? body : const {};
    final pages = CloudTranslationPages.parse(map['pages']);
    if (pages != null) {
      this.status = CloudTranslationStatus(enabled: true, tier: this.status?.tier ?? '', pages: pages);
      notifyListeners();
    }
    final list = map['translations'];
    return (
      translations: list is List && list.every((item) => item is String) ? list.cast<String>() : null,
      pagesUsedUp: map['error'] == 'pages',
    );
  }

  static CloudTranslationError error(String? code, CloudTranslationPages? pages) => switch (code) {
    'pages' => CloudTranslationError(CloudTranslationFailure.pagesUsedUp, resetsAt: pages?.resetsAt),
    'budget' => const CloudTranslationError(CloudTranslationFailure.budget),
    'refused' => const CloudTranslationError(CloudTranslationFailure.refused),
    'blocked' => const CloudTranslationError(CloudTranslationFailure.blocked),
    'off' || 'closed' => const CloudTranslationError(CloudTranslationFailure.off),
    'miss' => const CloudTranslationError(CloudTranslationFailure.miss),
    _ => const CloudTranslationError(CloudTranslationFailure.server),
  };

  /// More tries with the reader's own key when the model refuses a page, as the server does.
  static const ownKeyRetries = 3;

  /// Asks again (up to [ownKeyRetries] more times) when the model refuses the page or leaves every line of a page with
  /// dialogue empty.
  Future<List<String>> _sendOwn(Map request, String apiKey, CloudTranslationRequest page) async {
    for (var attempt = 0; ; attempt++) {
      try {
        final lines = await _send(request, apiKey, key.workspace, page.target);
        if (!silentRefusal(page.lines, lines) || attempt >= ownKeyRetries) return lines;
      } on CloudTranslationError catch (error) {
        if (error.kind != CloudTranslationFailure.refused || attempt >= ownKeyRetries) rethrow;
      }
    }
  }

  /// Every line empty although the page has dialogue (a line of 6 letters or more): a refusal without saying so.
  static bool silentRefusal(List<String> lines, List<String> translations) {
    if (translations.any((t) => t.trim().isNotEmpty)) return false;
    final letter = RegExp(r'\p{L}', unicode: true);
    return lines.any((line) => letter.allMatches(line).length >= 6);
  }

  /// Sends the server's request with the reader's own key and reads the translations from the answer.
  Future<List<String>> _send(Map request, String apiKey, String? workspace, String target) async {
    final (int status, List<int> data) result;
    try {
      result = await chat.transport.data(
        ChatHttpRequest(
          method: 'POST',
          url: anthropic,
          headers: {
            'x-api-key': apiKey,
            'anthropic-version': '2023-06-01',
            'content-type': 'application/json',
            if (workspace != null && workspace.isNotEmpty) 'anthropic-workspace-id': workspace,
          },
          body: utf8.encode(jsonEncode(request)),
          timeout: const Duration(seconds: 90),
        ),
      );
    } on Object {
      throw const CloudTranslationError(CloudTranslationFailure.offline);
    }
    Object? body;
    try {
      body = jsonDecode(utf8.decode(result.$2));
    } on FormatException {
      body = null;
    }
    final map = body is Map ? body : const {};
    if (result.$1 != 200) {
      final message = map['error'] is Map && (map['error'] as Map)['message'] is String ? (map['error'] as Map)['message'] as String : 'HTTP ${result.$1}';
      throw CloudTranslationError(CloudTranslationFailure.ownKey, detail: message.length > 200 ? message.substring(0, 200) : message);
    }
    if (map['stop_reason'] == 'refusal') throw const CloudTranslationError(CloudTranslationFailure.refused);
    final text = [
      for (final block in map['content'] is List ? map['content'] as List : const [])
        if (block is Map && block['type'] == 'text' && block['text'] is String) block['text'] as String,
    ].join();
    return translations(text, target) ?? (throw const CloudTranslationError(CloudTranslationFailure.server));
  }

  /// `{"translations": [...]}`; leftover small っ/ッ next to punctuation or at a line's end are dropped unless the
  /// target is Japanese (as the server does).
  static List<String>? translations(String text, String target) {
    Object? body;
    try {
      body = jsonDecode(text);
    } on FormatException {
      return null;
    }
    if (body is! Map || body['translations'] is! List) return null;
    final list = body['translations'] as List;
    if (!list.every((item) => item is String)) return null;
    final lines = list.cast<String>();
    if (target.startsWith('ja')) return lines;
    final tsu = RegExp(r'[っッ]+(?=[^぀-ヿ一-鿿]|$)');
    return [for (final line in lines) line.replaceAll(tsu, '')];
  }
}
