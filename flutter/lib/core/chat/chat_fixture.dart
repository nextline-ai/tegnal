import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/services.dart' show rootBundle;

import '../video/video_models.dart';
import 'chat_client.dart';
import 'chat_models.dart';
import 'chat_store.dart';

/// Debug launch flags for the chatbots, so screens can be checked without the real server or any model call, as
/// `ChatUITestSupport` does on iOS:
/// - `--dart-define=TEGNAL_CHAT_FIXTURE=all`: everything is canned (registering, codes, the bots, credits, answers
///   replayed as SSE). Codes: `fixture` (tier 베타 테스터), `review` (tier 앱 심사), `coupon` (10,000 bonus credits once,
///   for six months), `expired`.
/// - `TEGNAL_CHAT_FIXTURE=chat`: registering, codes and the bot list go to the server (`TEGNAL_CHAT_BASE=…`, e.g.
///   `wrangler dev`); only `/v1/chat` is canned.
/// - `TEGNAL_CHAT_UNLOCKED=true` starts with the tester tier; `TEGNAL_CHAT_NOTICE_ACCEPTED=true` skips the notice;
///   `TEGNAL_CHAT_LOW_CREDITS=true` starts with 50 credits left this week (enough only for the cheapest picks);
///   `TEGNAL_CHAT_CLOSED=true` lists the bots with the beta paused; `TEGNAL_CHAT_THREADS=true` starts with several
///   conversations, one of them in the old one-per-bot file (so the migration runs) and one ending in a cut-off answer;
///   `TEGNAL_CHAT_CODE_DRAFT=coupon` fills the code field (fixture codes only; it shows on screen).
/// - `TEGNAL_CHAT_CODE` (debug builds, real server): redeemed once at launch without ever being shown, for live checks
///   with a real code, which must not appear on screen or in logs.
/// - Video mode (§11.2): `TEGNAL_CHAT_VIDEO=true` lends the chats made-up videos ([ChatFixtureVideos]) and counts as a
///   connected video website (nothing is written to the library). The coach here has the exercise card but not `videos`
///   (video cards). A message with "영상" or "video" then gets an exercise with reference images and reference videos, one
///   with "영상만" or "only video" an exercise with reference videos alone — when the app says it supports videos; without
///   that, an exercise with reference images. With
///   `TEGNAL_CHAT_THREADS=true` one conversation has the coach's video cards and a finished video exercise.
/// The fixture keeps its token in memory and its files in a temporary folder that starts empty each launch.
abstract final class ChatFixture {
  static const _mode = String.fromEnvironment('TEGNAL_CHAT_FIXTURE');
  static const _unlocked = bool.fromEnvironment('TEGNAL_CHAT_UNLOCKED');
  static const _noticeAccepted = bool.fromEnvironment('TEGNAL_CHAT_NOTICE_ACCEPTED');
  static const _lowCredits = bool.fromEnvironment('TEGNAL_CHAT_LOW_CREDITS');
  static const _closed = bool.fromEnvironment('TEGNAL_CHAT_CLOSED');
  static const _threads = bool.fromEnvironment('TEGNAL_CHAT_THREADS');
  static const _codeDraft = String.fromEnvironment('TEGNAL_CHAT_CODE_DRAFT');
  static const _hiddenCode = String.fromEnvironment('TEGNAL_CHAT_CODE');
  static const _video = bool.fromEnvironment('TEGNAL_CHAT_VIDEO');
  static const _pet = String.fromEnvironment('TEGNAL_CHAT_PET');

  /// `TEGNAL_CHAT_PET=on|open|replies`: the censor-holding character (`pet-fixture`, the published character's poses) sits
  /// on the screen with a running task, its panel open, or the answers after Done. Use with `TEGNAL_MODE=booru` and
  /// `TEGNAL_FIXTURE=on` so Image Mode has pictures without a site (iOS `--chat-pet`).
  static String? get petStage => kReleaseMode || _pet.isEmpty || mode == null ? null : _pet;

  /// §11.2: made-up videos for the chats, in a debug fixture run with `TEGNAL_CHAT_VIDEO=true`.
  static VideoProviding? get videoSource => kReleaseMode || !_video ? null : ChatFixtureVideos.shared;

  static String? get mode => kReleaseMode || _mode.isEmpty ? null : (_mode == 'on' ? 'all' : _mode);

  /// What the code field starts with (debug fixtures only).
  static String? get codeDraft => kReleaseMode || _codeDraft.isEmpty ? null : _codeDraft;

  /// Redeems `TEGNAL_CHAT_CODE` once, in a debug build, without showing it anywhere.
  static ChatStore redeemHidden(ChatStore store) {
    if (!kReleaseMode && _hiddenCode.isNotEmpty) unawaited(store.redeem(_hiddenCode));
    return store;
  }

  static ChatStore? store() {
    final mode = ChatFixture.mode;
    if (mode == null) return null;
    final folder = Directory('${Directory.systemTemp.path}/ChatFixture');
    try {
      if (folder.existsSync()) folder.deleteSync(recursive: true);
    } on FileSystemException {
      // A leftover folder is overwritten as it is used.
    }
    final disk = ChatDisk(folder);
    if (_noticeAccepted) disk.saveState(disk.state()..noticeAccepted = true);
    if (_threads) seed(disk);
    final transport = ChatFixtureTransport(cannedEverything: mode == 'all');
    if (_unlocked) transport.device.setTier('베타 테스터', weekly: 5000);
    if (_lowCredits) transport.device.weeklyLeft = 50;
    if (_closed) transport.device.access = 'closed';
    final pet = petStage;
    if (pet != null) {
      if (ChatBotList.parse(jsonDecode(ChatFixtureTransport.bots(transport.device))) case final list?) disk.saveBots(list);
    }
    final petThread = pet == null ? null : seedPet(disk);
    final store = ChatStore(
      client: ChatClient(transport: transport),
      credentials: MemoryChatCredentials(device: '00000000-0000-4000-8000-000000000001'),
      disk: disk,
    );
    if (petThread != null) {
      // After the app has set where Image Mode is, so her task opens there as it does for a real answer.
      Future<void>.delayed(const Duration(milliseconds: 1500), () async {
        store.playForFixture(petThread);
        if (pet == 'replies') {
          await Future<void>.delayed(const Duration(seconds: 1));
          store.finishRun(completed: true);
        }
      });
    }
    return store;
  }

  /// Her conversation: a greeting with a timed task in it.
  static String seedPet(ChatDisk disk) {
    final now = DateTime.now();
    final messages = [
      ChatMessage(role: ChatRole.user, text: '시작할게', date: now.subtract(const Duration(seconds: 60))),
      ChatMessage(
        role: ChatRole.assistant,
        text: '후후, 왔네. 이번엔 **2분**이야. 내가 고른 그림만 보고 있어. 다 보면 말 걸어.',
        tools: [
          ChatToolCall(
            name: 'exercise',
            input: {
              'title': '2분 동안 보기',
              'instruction': '창 안만 보기.',
              'tags': ['solo'],
              'goal': {'kind': 'time', 'value': 120},
            },
          ),
        ],
        date: now.subtract(const Duration(seconds: 50)),
      ),
    ];
    final thread = ChatThread(bot: 'pet-fixture', created: messages.first.date, updated: messages.last.date, count: messages.length);
    disk.saveMessages(messages, thread.id);
    final preview = ChatThread.previewOf(messages);
    thread
      ..preview = preview.text
      ..previewMine = preview.mine;
    disk.saveThreads([thread]);
    return thread.id;
  }

  /// Several conversations: the coach's in the old file, the others in the new store, at different times.
  static void seed(ChatDisk disk) {
    final now = DateTime.now();
    DateTime at(Duration ago) => now.subtract(ago);
    const hour = Duration(hours: 1);
    Duration seconds(int value) => Duration(seconds: value);
    disk.saveLegacy([
      ChatMessage(role: ChatRole.user, text: '손이 너무 어려워요', date: at(hour * 30)),
      ChatMessage(role: ChatRole.assistant, text: '손은 상자 두 개로 먼저 잡아 보면 쉬워져요. 손바닥 상자, 손가락 상자!', date: at(hour * 30 - seconds(20))),
    ], 'croquis-coach');
    final threads = <ChatThread>[];
    void add(String bot, List<ChatMessage> messages) {
      final thread = ChatThread(bot: bot, created: messages.first.date, updated: messages.last.date, count: messages.length);
      disk.saveMessages(messages, thread.id);
      final preview = ChatThread.previewOf(messages);
      thread
        ..preview = preview.text
        ..previewMine = preview.mine;
      threads.add(thread);
    }

    add('cafe-haru', [
      ChatMessage(role: ChatRole.assistant, text: '어, {{user}} 왔네! 오늘은 따뜻한 걸로 줄까?', date: at(hour * 50), start: 'rainy'),
      ChatMessage(role: ChatRole.user, text: '응, 라테 한 잔', date: at(hour * 50 - seconds(30))),
      ChatMessage(role: ChatRole.assistant, text: '*컵을 내려놓으며* 여기, 따뜻한 라테! 오늘 하루는 어땠어?', date: at(hour * 50 - seconds(40)), cost: 46),
    ]);
    add('cafe-haru', [
      ChatMessage(role: ChatRole.assistant, text: '어, {{user}} 왔네! 오늘은 따뜻한 걸로 줄까?', date: at(hour * 120), start: 'rainy'),
      ChatMessage(role: ChatRole.user, text: '추천 메뉴 있어?', date: at(hour * 120 - seconds(30))),
      ChatMessage(role: ChatRole.assistant, text: '오늘은 **시나몬 라테**! 비 오는 날엔 이게 최고야.', date: at(hour * 120 - seconds(40)), cost: 38),
    ]);
    add('star-academy', [
      ChatMessage(role: ChatRole.assistant, text: '```\n이름: {{user}}\n등급: F\n장소: 대강당\n```\n강당이 술렁인다. 누군가 웃음을 참지 못한다.', date: at(hour * 26), start: 'ceremony'),
      ChatMessage(role: ChatRole.user, text: '이어서', date: at(hour * 26 - seconds(30))),
      ChatMessage(role: ChatRole.assistant, text: '"다음, 앞으로." 교수가 수정구를 들어 올린다.', date: at(hour * 26 - seconds(50)), cost: 41),
    ]);
    add('croquis-coach', [
      ChatMessage(role: ChatRole.user, text: '영상으로 동세를 보고 싶어요', date: at(hour * 3)),
      ChatMessage(
        role: ChatRole.assistant,
        text: '좋아요. 크로키 영상부터 볼까요?',
        tools: [
          ChatToolCall(name: 'videos', input: {'query': 'figure drawing', 'caption': '동세 크로키 영상'}),
          ChatToolCall(
            name: 'exercise',
            input: {
              'title': '영상 보고 30초 크로키',
              'instruction': '영상을 멈춰 가며 동세선만 잡아 보세요.',
              'tags': <String>[],
              'goal': {'kind': 'count', 'value': 5},
              'media': 'video',
              'query': 'figure drawing',
            },
            result: 'completed',
            outcome: const ChatExerciseOutcome(completed: true, count: 5, goal: 5),
          ),
        ],
        date: at(hour * 3 - seconds(20)),
      ),
    ]);
    add('moon-inn', [
      ChatMessage(role: ChatRole.user, text: '여관 안으로 들어간다', date: at(hour * 2)),
      ChatMessage(
        role: ChatRole.assistant,
        text: ChatFixtureTransport.novelAnswer(first: true),
        stop: 'max_tokens',
        date: at(hour * 2 - seconds(30)),
        cost: 318,
      ),
    ]);
    disk.saveThreads(threads);
  }
}

/// The fixture server's view of this device: its tier, credits and coupons (§9, §10).
class ChatFixtureDevice {
  String tier = '';
  int weekly = 1000;
  int weeklyLeft = 640;
  int bonus = 0;
  DateTime? bonusExpires;
  final coupons = <String>{};
  String access = 'code';

  /// §12: summaries made (`/v1/compact` calls answered).
  int compactions = 0;
  bool get unlocked => tier.isNotEmpty;

  void setTier(String label, {required int weekly}) {
    final used = this.weekly - weeklyLeft;
    tier = label;
    this.weekly = weekly;
    weeklyLeft = math.max(0, weekly - used);
  }

  /// The next Monday 00:00 in Korea (§10.1): Sunday 15:00 UTC.
  String get resetsAt {
    final now = DateTime.now().toUtc();
    var next = DateTime.utc(now.year, now.month, now.day, 15);
    while (next.weekday != DateTime.sunday || !next.isAfter(now)) {
      next = next.add(const Duration(days: 1));
    }
    return ChatDate.format(next);
  }

  String get credits {
    final expiry = bonusExpires == null ? 'null' : '"${ChatDate.format(bonusExpires!)}"';
    return '{"weekly":$weekly,"weeklyLeft":$weeklyLeft,"bonus":$bonus,"resetsAt":"$resetsAt","bonusExpiresAt":$expiry}';
  }

  void spend(int cost) {
    final fromWeek = math.min(weeklyLeft, cost);
    weeklyLeft -= fromWeek;
    bonus = math.max(0, bonus - (cost - fromWeek));
    if (bonus == 0) bonusExpires = null;
  }
}

/// Replays canned answers. The chat answer depends on the last message: an exercise first, pictures after a finished
/// exercise, choices after a skipped one.
class ChatFixtureTransport implements ChatTransport {
  ChatFixtureTransport({required this.cannedEverything, ChatTransport? network}) : _network = network ?? HttpChatTransport();
  final bool cannedEverything;
  final ChatTransport _network;
  final device = ChatFixtureDevice();

  /// Time between pieces, so streaming shows; tests make it zero.
  Duration pace = const Duration(milliseconds: 25);

  /// §12: the fixture server's window for every bot. A longer request gets the hint to keep the newest half.
  static const window = 8;

  /// Estimated credits per message, by model and reasoning (§9.1), as the fixture's server would report them.
  static const costs = {
    'claude-haiku-5-5': {'low': 40, 'medium': 58, 'high': 86},
    'claude-sonnet-5-5': {'low': 150, 'medium': 220, 'high': 320},
  };

  static String bots(ChatFixtureDevice device) =>
      '''
{"access": "${device.access}", "unlocked": ${device.unlocked}, "tier": "${device.tier}", "credits": ${device.credits},
 "notice": {"ko": "베타 테스트 중입니다. 의견은 디스코드로 보내 주세요.", "en": "This is a beta. Send feedback on Discord.", "ja": "ベータテスト中です。ご意見はDiscordへ。"},
 "bots": [
  {"id": "croquis-coach", "revision": 1, "order": 10, "name": {"ko": "크로키 코치", "en": "Croquis Coach", "ja": "クロッキーコーチ"},
   "summary": {"ko": "약점을 말하면 과제를 내 줘요", "en": "Tell it what feels weak and get an exercise", "ja": "苦手を話すと課題を出してくれます"},
   "greeting": {"ko": "안녕하세요! 요즘 그림에서 어떤 점이 아쉬운가요?", "en": "Hi! What has been bothering you in your drawings lately?", "ja": "こんにちは！最近の絵で気になるところはありますか？"},
   "safe": true, "color": "8E5CF6", "product": null, "minBuild": {"ios": 1, "android": 1}, "capabilities": ["exercise", "images", "choices"], "futureField": true,
   "view": "chat", "models": ["claude-haiku-5-5"], "efforts": ["low"],
   "options": {"models": [{"id": "claude-haiku-5-5", "cost": 9}], "efforts": [{"id": "low", "cost": 9}], "default": {"model": "claude-haiku-5-5", "effort": "low", "cost": 9}, "costs": {"claude-haiku-5-5": {"low": 9}}}},
  {"id": "pose-mentor", "revision": 1, "order": 20, "name": {"ko": "포즈 멘토", "en": "Pose Mentor", "ja": "ポーズメンター"},
   "summary": {"ko": "보석으로 여는 챗봇", "en": "A chatbot opened with gems", "ja": "ジェムで開くチャットボット"},
   "safe": true, "color": "0A84FF", "product": "chatbot.pose-mentor", "capabilities": ["choices"]},
  {"id": "voice-tutor", "revision": 1, "order": 30, "name": "Voice Tutor", "summary": {"ko": "다음 버전에서 쓸 수 있어요", "en": "Needs a newer app"},
   "safe": true, "color": "E8743B", "product": null, "capabilities": ["voice"]},
$characters,$novel${device.unlocked ? tester : ''}${ChatFixture.petStage != null ? pet : ''}
 ]}''';

  /// Two character bots shaped like imported ones (§7): starts, pictures, a long introduction, `{{user}}`. Invented text.
  static const characters = r'''
  {"id": "cafe-haru", "revision": 1, "order": 5, "safe": true, "color": "D9822B", "product": null, "capabilities": [],
   "name": {"ko": "카페 하루", "en": "Cafe Haru", "ja": "カフェ・ハル"},
   "summary": {"ko": "골목 카페의 수다쟁이 바리스타", "en": "The chatty barista of a back-street cafe"},
   "description": "골목 끝 작은 카페의 바리스타 **하루**와 이야기해요.\n\n- 메뉴를 추천받거나\n- 오늘 있었던 일을 털어놓아도 좋아요\n\n> 비 오는 날엔 창가 자리가 비어 있어요.",
   "hashtags": ["일상", "카페", "힐링"], "userName": "손님", "avatar": "https://fixture.invalid/chat/cover-haru.png",
   "images": [{"name": "웃음", "url": "https://fixture.invalid/chat/smile.png"}, {"name": "라테", "url": "https://fixture.invalid/chat/latte.png"}],
   "view": "chat", "models": ["claude-haiku-5-5", "claude-sonnet-5-5"], "efforts": ["low"],
   "options": {"models": [{"id": "claude-haiku-5-5", "cost": 40}, {"id": "claude-sonnet-5-5", "cost": 150}], "efforts": [{"id": "low", "cost": 40}],
               "default": {"model": "claude-haiku-5-5", "effort": "low", "cost": 40}, "costs": {"claude-haiku-5-5": {"low": 40}, "claude-sonnet-5-5": {"low": 150}}},
   "starts": [{"id": "rainy", "title": "비 오는 오후", "situation": "비 오는 오후, {{user}}는 늘 가던 골목 카페의 문을 연다. 종소리가 작게 울린다.",
               "message": "어, {{user}} 왔네! 오늘은 따뜻한 걸로 줄까?", "guide": "하루와 편하게 이야기해 보세요. 메뉴를 물어봐도 좋아요.",
               "suggestions": ["따뜻한 라테 주세요", "오늘 추천 메뉴는 뭐야?"]}]},
  {"id": "star-academy", "revision": 1, "order": 6, "safe": true, "color": "3D6FD6", "product": null, "capabilities": [],
   "name": {"ko": "별빛 아카데미", "en": "Starlight Academy"},
   "summary": {"ko": "직접 이끄는 마법 학교 이야기", "en": "A magic-school story you steer"},
   "description": "## 인터랙티브 웹소설\n\n\"이어서\"를 보내면 이야기가 계속돼요. 원하는 전개를 짧게 적으면 그쪽으로 흘러가요.\n\n1. 입학식에서 시작하거나\n2. 기숙사 첫날 밤에서 시작할 수 있어요",
   "hashtags": ["판타지", "학원", "웹소설"], "userName": "당신", "view": "chat", "continueText": "이어서",
   "starts": [
     {"id": "ceremony", "title": "입학식", "situation": "별빛 아카데미 입학식 날. {{user}}는 마력 측정에서 가장 낮은 등급을 받았다.",
      "message": "```\n이름: {{user}}\n등급: F\n장소: 대강당\n```\n강당이 술렁인다. 누군가 웃음을 참지 못한다.", "guide": "\"이어서\"를 보내면 다음 장면으로 넘어가요.", "suggestions": ["이어서"]},
     {"id": "dorm", "title": "기숙사 첫날", "situation": "입학 첫날 밤, {{user}}는 낡은 기숙사 방에서 짐을 푼다.",
      "message": "창밖으로 별이 쏟아진다. 문 너머에서 발소리가 멈춘다.", "guide": "", "suggestions": ["문을 열어 본다", "이어서"]}]}''';

  /// A novel-view bot (§8.3) with two models × three reasoning levels and a costs table (§8.7). Invented text.
  static String get novel =>
      '''
  {"id": "moon-inn", "revision": 1, "order": 4, "safe": true, "color": "6E56CF", "product": null, "capabilities": [],
   "name": {"ko": "달빛 여관", "en": "Moonlit Inn"},
   "summary": {"ko": "안개 낀 고갯길 여관의 하룻밤", "en": "One night at an inn on a foggy pass"},
   "hashtags": ["판타지", "소설", "미스터리"], "userName": "나그네", "avatar": "https://fixture.invalid/chat/cover-moon.png",
   "images": [{"name": "등불", "url": "https://fixture.invalid/chat/lamp.png"}],
   "view": "novel", "continueText": "이어서",
   "models": ["claude-haiku-5-5", "claude-sonnet-5-5"], "efforts": ["low", "medium", "high"],
   "options": {"models": [{"id": "claude-haiku-5-5", "cost": 58}, {"id": "claude-sonnet-5-5", "cost": 220}],
               "efforts": [{"id": "low", "cost": 150}, {"id": "medium", "cost": 220}, {"id": "high", "cost": 320}],
               "default": {"model": "claude-sonnet-5-5", "effort": "medium", "cost": 220},
               "costs": ${jsonEncode(costs)}},
   "starts": [{"id": "fog", "title": "안개 낀 밤", "situation": "고갯길에 안개가 내려앉았다. {{user}}는 젖은 망토를 털며 \\"달빛 여관\\"이라 적힌 낡은 간판 아래에 선다.",
               "message": "삐걱, 문이 열린다. 카운터 너머의 여주인이 고개를 든다.\\n\\n“이 시간에 손님이라니. 방은 하나 남았어요.”", "guide": "행동이나 말을 짧게 적어 보세요.", "suggestions": ["방을 달라고 한다", "주변을 둘러본다"]}]}''';

  /// Long quoted prose: straight, curly and corner quotes, one nested, a picture, and a status window. The first part stops
  /// inside the status window, as an answer cut by its length limit does.
  static String novelAnswer({required bool first}) {
    if (first) {
      return '여주인은 장부를 덮고 촛대를 집어 든다. 불빛이 흔들리며 벽에 걸린 낡은 지도를 비춘다.\n\n'
          '"고개를 넘어오셨어요? 요즘 그 길로 오는 사람은 드문데." 그녀가 열쇠 꾸러미를 흔든다. "2층 맨 끝 방이에요. 창문은 꼭 닫아 두세요."\n\n'
          '<img name="등불">\n\n'
          '복도 끝에서 누군가 낮게 웃는다. 여주인의 눈썹이 잠깐 움직인다.\n\n'
          '“신경 쓰지 마세요. 단골이에요. 저 사람 말로는 「안개가 짙은 밤엔 『그분』이 내려온다」나 뭐라나.” 그녀는 대수롭지 않다는 듯 어깨를 으쓱한다.\n\n'
          '계단은 한 칸 오를 때마다 다른 소리를 낸다. 방문 앞에 서자 안쪽에서 희미한 온기가 느껴진다.\n\n'
          '```\n[상태]\n장소: 달빛 여관 2층\n시간: 자정 무렵\n소지품: 젖은 망토, 열쇠';
    }
    return '호감도: 여주인 +1\n```\n\n"이 방, 생각보다 따뜻하네." 혼잣말이 방 안에 오래 머문다.';
  }

  /// The censor-holding character for `TEGNAL_CHAT_PET`: invented text, the published character's pose pictures.
  static const pet = '''
,
  {"id": "pet-fixture", "revision": 1, "order": 3, "safe": false, "color": "E11D48", "product": null,
   "capabilities": ["exercise", "choices", "censor_preset", "censor_lock"],
   "name": {"ko": "도트", "en": "Dot", "ja": "ドット"}, "summary": {"ko": "화면에 앉아 있는 캐릭터", "en": "A character who sits on the screen"},
   "view": "chat",
   "images": [{"name": "idle", "url": "https://addons.nextline.work/v1/chat/dot/62f30268d446-idle.jpg"},
              {"name": "talk", "url": "https://addons.nextline.work/v1/chat/dot/835b3a771664-talk.jpg"},
              {"name": "wait", "url": "https://addons.nextline.work/v1/chat/dot/0e9ffdf43d53-wait.jpg"},
              {"name": "mercy", "url": "https://addons.nextline.work/v1/chat/dot/a34eeab58f79-mercy.jpg"},
              {"name": "caught", "url": "https://addons.nextline.work/v1/chat/dot/d3f3f06a9add-caught.jpg"},
              {"name": "done", "url": "https://addons.nextline.work/v1/chat/dot/751d6660f520-done.jpg"}],
   "poses": [{"when": "unlocked", "image": "caught"}, {"when": "speaking", "image": "talk"}, {"when": "finished", "image": "done"},
             {"when": "paused", "image": "wait"}, {"when": "staying", "image": "mercy"}, {"when": "playing", "image": "idle"}]}''';

  static const tester = '''
,
  {"id": "sketch-buddy", "revision": 1, "order": 40, "safe": false, "name": {"ko": "스케치 친구", "en": "Sketch Buddy", "ja": "スケッチ仲間"},
   "summary": {"ko": "테스터용 대화 챗봇", "en": "A chatbot for testers", "ja": "テスター向けのチャットボット"},
   "greeting": {"ko": "안녕! 오늘은 뭘 그렸어?", "en": "Hi! What did you draw today?"}, "color": "2F9E62", "product": null, "capabilities": ["choices"]}''';

  @override
  Future<(int, List<int>)> data(ChatHttpRequest request) async {
    if (!cannedEverything) return _network.data(request);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final path = request.url.path;
    if (path.endsWith('/v1/redeem')) {
      final body = jsonDecode(utf8.decode(request.body ?? const []));
      final code = body is Map && body['code'] is String ? (body['code'] as String).trim().toLowerCase() : null;
      var kind = 'null', granted = 'null';
      switch (code) {
        case null:
          break;
        case 'fixture':
          device.setTier('베타 테스터', weekly: 5000);
          kind = '"tier"';
        case 'review':
          device.setTier('앱 심사', weekly: 20000);
          kind = '"tier"';
        case 'coupon':
          if (!device.coupons.add('coupon')) return (403, utf8.encode('{"error":"used"}'));
          device
            ..bonus += 10000
            ..bonusExpires = DateTime.now().toUtc().add(const Duration(days: 182));
          kind = '"coupon"';
          granted = '10000';
        case 'expired':
          return (403, utf8.encode('{"error":"expired"}'));
        default:
          return (403, utf8.encode('{"error":"code"}'));
      }
      final expires = device.bonusExpires == null ? 'null' : '"${ChatDate.format(device.bonusExpires!)}"';
      return (
        200,
        utf8.encode(
          '{"token":"fixture-token","unlocked":${device.unlocked},"tier":"${device.tier}","kind":$kind,"granted":$granted,"credits":${device.credits},"expiresAt":$expires}',
        ),
      );
    }
    if (path.endsWith('/v1/bots')) return (200, utf8.encode(bots(device)));
    if (path.endsWith('/v1/compact')) {
      // §12: a canned summary that says what it folded (no model), charged like an answer.
      final body = jsonDecode(utf8.decode(request.body ?? const [])) as Map<String, Object?>;
      device
        ..compactions += 1
        ..spend(2);
      final folded = (body['messages'] as List?)?.length ?? 0;
      final text = 'Fixture summary #${device.compactions}: $folded messages${body['summary'] == null ? '' : ' and the earlier summary'}';
      return (200, utf8.encode('{"summary":{"text":${jsonEncode(text)}},"cost":2,"credits":${device.credits}}'));
    }
    return (404, utf8.encode('{"error":"not_found"}'));
  }

  @override
  Future<(int, Stream<List<int>>)> stream(ChatHttpRequest request) async {
    if (!request.url.path.endsWith('/v1/chat')) return _network.stream(request);
    final body = jsonDecode(utf8.decode(request.body ?? const [])) as Map<String, Object?>;
    final bot = body['bot'];
    final messages = body['messages'] as List;
    final last = messages.last as Map;
    // Credits (§9.1): the estimate must be covered before anything is sent; the actual cost is taken at the end.
    final model = body['model'] as String?, effort = body['effort'] as String?;
    final estimate = switch (bot) {
      'moon-inn' => costs[model ?? 'claude-sonnet-5-5']?[effort ?? 'medium'] ?? 220,
      'cafe-haru' => model == 'claude-sonnet-5-5' ? 150 : 40,
      'croquis-coach' => 9,
      _ => 40,
    };
    if (device.weeklyLeft + device.bonus < estimate) return (429, Stream<List<int>>.value(utf8.encode('{"error":"credits"}')));
    final cost = math.max(1, estimate + messages.length % 7 - 3);
    device.spend(cost);
    final hint = messages.length > window ? ',"compact":{"keep":${window ~/ 2}}' : '';
    final done = '{"stop":"end_turn","cost":$cost,"credits":${device.credits}$hint}';
    if (bot == 'moon-inn') {
      // The first answer stops at its length limit inside the status window; "이어서" finishes it.
      final continuing = last['text'] == '이어서';
      final cut = '{"stop":"max_tokens","cost":$cost,"credits":${device.credits}$hint}';
      return (200, _replay(characterAnswer(novelAnswer(first: !continuing), done: continuing ? done : cut), size: 19, delay: 400));
    }
    if (bot == 'sketch-buddy' && !device.unlocked) {
      // A tester bot on a device without the code.
      return (403, Stream<List<int>>.value(utf8.encode('{"error":"code"}')));
    }
    final korean = body['locale'] == 'ko';
    final results = (last['results'] as List?)?.cast<String>() ?? const [];
    if (bot == 'cafe-haru' || bot == 'star-academy') {
      final text = bot == 'cafe-haru'
          ? '*컵을 내려놓으며* 여기, 따뜻한 라테!\n<img name="라테">\n오늘은 **우유 거품**을 조금 더 올렸어. 맛있으면 웃어 줘.\n<img name="없는 그림">'
          : '## 제2장. 측정의 날\n\n강당 안이 조용해진다. 교수가 수정구를 들어 올린다.\n\n> "다음, 앞으로."\n\n발걸음이 무겁다. 사람들의 시선이 꽂힌다.\n\n- 수정구가 희미하게 빛난다\n- 누군가 숨을 삼킨다\n\n```\n[상태]\n이름: 당신\n마력: ??? (측정 불가)\n호감도: 에이린 +3\n```';
      return (200, _replay(characterAnswer(text, done: done), size: 19, delay: 400));
    }
    final events = <(String, String)>[];
    void text(String value) {
      // Split mid-word, as the model streams.
      for (var i = 0; i < value.length; i += 7) {
        events.add(('text', jsonEncode({'delta': value.substring(i, i + 7 > value.length ? value.length : i + 7)})));
      }
    }

    String choices(List<String> options) => jsonEncode({
      'name': 'choices',
      'input': {'options': options},
    });
    final said = (last['text'] as String? ?? '');
    final wantsVideo = said.contains('영상') || said.toLowerCase().contains('video');
    final videoOnly = said.contains('영상만') || said.toLowerCase().contains('only video');
    final supports = (body['supports'] as List?)?.cast<String>() ?? const [];
    if (wantsVideo && supports.contains('videos')) {
      // §11.2: the app said it can show videos now; the exercise carries its own references, no video cards needed.
      text(korean ? '좋아요! 영상을 보면서 동세만 빠르게 잡아 봐요.' : 'Sure! Catch just the gesture while you watch.');
      events.add((
        'tool',
        jsonEncode({
          'name': 'exercise',
          'input': {
            'title': korean ? (videoOnly ? '영상 보고 동세 크로키' : '사진과 영상으로 동세 크로키') : 'Gesture drawing from video',
            'instruction': korean ? '영상을 멈춰 가며 30초 안에 동세선만 잡아 보세요.' : 'Pause the video and catch the line of action in 30 seconds.',
            'tags': videoOnly ? <String>[] : ['dynamic_pose', 'solo'],
            'goal': {'kind': 'time', 'value': 120},
            'query': 'figure drawing',
          },
        }),
      ));
    } else if (wantsVideo) {
      // An app that cannot show videos now gets an exercise with pictures, as the server offers it no query.
      text(korean ? '지금은 영상 대신 사진으로 해 봐요.' : "Let's use pictures instead for now.");
      events.add((
        'tool',
        jsonEncode({
          'name': 'exercise',
          'input': {
            'title': korean ? '사진으로 동세 크로키' : 'Gesture from pictures',
            'instruction': '',
            'tags': ['dynamic_pose', 'solo'],
            'goal': {'kind': 'time', 'value': 120},
          },
        }),
      ));
    } else if (results.contains('completed')) {
      text(
        korean
            ? '잘했어요! **명암 단계**가 한결 또렷해졌을 거예요. 참고로 역광 사진 몇 장을 볼까요?'
            : 'Well done! Your **value steps** should read more clearly now. Here are a few backlit pictures.',
      );
      events.add((
        'tool',
        jsonEncode({
          'name': 'images',
          'input': {
            'tags': ['backlighting', 'solo'],
            'caption': korean ? '역광에서 명암 보기' : 'Values in backlight',
          },
        }),
      ));
      events.add(('tool', choices(korean ? ['어려웠어요', '쉬웠어요'] : ['It was hard', 'It was easy'])));
    } else if (said.contains('쉬운') || said.toLowerCase().contains('easier')) {
      text(korean ? '좋아요. 가볍게 한 장만 그려 봐요.' : 'Sure. Just one quick drawing.');
      events.add((
        'tool',
        jsonEncode({
          'name': 'exercise',
          'input': {
            'title': korean ? '30초 동세 한 장' : 'One 30-second gesture',
            'instruction': korean ? '선 몇 개로 몸의 흐름만 잡아 보세요.' : "Catch the body's flow in a few lines.",
            'tags': ['solo', 'dynamic_pose'],
            'goal': {'kind': 'count', 'value': 1},
          },
        }),
      ));
    } else if (results.contains('skipped')) {
      text(korean ? '괜찮아요. 다른 방향으로 해 볼까요?' : 'No problem. Shall we try another way?');
      events.add(('tool', choices(korean ? ['짧은 동세 크로키', '손 그리기'] : ['Quick gesture drawings', 'Hands'])));
    } else {
      text(
        korean
            ? '그럼 명암을 세 단계로 나눠 보는 연습부터 해 볼까요? 밝은 면, 중간, 그림자만 남기고 나머지는 생략해요.'
            : "Let's start by splitting values into three steps: light, middle and shadow. Leave everything else out.",
      );
      events.add((
        'tool',
        jsonEncode({
          'name': 'exercise',
          'input': {
            'title': korean ? '명암 3단계 크로키' : 'Three-value croquis',
            'instruction': korean
                ? '참고 이미지 한 장을 골라 밝은 면·중간·그림자 세 톤으로만 칠해 보세요.'
                : 'Pick one reference and shade it with three tones only: light, middle and shadow.',
            'tags': ['solo', 'monochrome', 'chiaroscuro'],
            'goal': {'kind': 'time', 'value': 300},
          },
        }),
      ));
      events.add(('tool', choices(korean ? ['시작할게요', '더 쉬운 과제'] : ["I'll start", 'Something easier'])));
    }
    events.add(('done', done));
    return (200, _replay(events.map((event) => 'event: ${event.$1}\ndata: ${event.$2}\n\n').join(), size: 23, delay: 500));
  }

  /// Character answers as SSE: Markdown, picture tags and status windows, cut into small pieces as the model streams.
  static String characterAnswer(String value, {required String done}) {
    final events = <(String, String)>[];
    final runes = value.runes.toList();
    for (var i = 0; i < runes.length; i += 5) {
      events.add(('text', jsonEncode({'delta': String.fromCharCodes(runes.sublist(i, i + 5 > runes.length ? runes.length : i + 5))})));
    }
    events.add(('done', done));
    return events.map((event) => 'event: ${event.$1}\ndata: ${event.$2}\n\n').join();
  }

  /// The wire in pieces of odd sizes, cutting lines and characters, as a network does.
  Stream<List<int>> _replay(String wire, {required int size, required int delay}) async* {
    final bytes = utf8.encode(wire);
    if (pace > Duration.zero) await Future<void>.delayed(Duration(milliseconds: delay));
    for (var index = 0; index < bytes.length; index += size) {
      yield bytes.sublist(index, index + size > bytes.length ? bytes.length : index + size);
      if (pace > Duration.zero) await Future<void>.delayed(pace);
    }
  }
}

/// Made-up videos for the chats' fixture (§11.2), as `VideoFixtureSource` on iOS: twelve a page, no website asked. A video
/// has no stream to play, so the player shows video mode's own "could not read" state.
class ChatFixtureVideos implements VideoProviding {
  static final shared = ChatFixtureVideos();
  static const _titles = [
    'Morning light over the harbor',
    'A walk through the old town',
    'Rain on the window, late evening',
    'Summer rooftop session',
    'Quiet afternoon in the studio',
    'Night drive along the coast',
    'Garden party highlights',
    'Behind the scenes, part two',
  ];

  static VideoItem item(int index) => VideoItem(
    key: 'fixture$index',
    title: _titles[index % _titles.length] + (index >= _titles.length ? ' ${index ~/ _titles.length + 1}' : ''),
    duration: 312 + (index * 97) % 2400,
    views: 12400 + (index * 318000) % 9000000,
    rating: 78 + index % 20,
    isHD: index % 3 == 0,
  );

  @override
  Future<VideoPage> feed(VideoFeedRequest request, int page) async {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final scope = request.scope;
    if (scope is VideoSearchScope && scope.text == 'empty') return const VideoPage(items: [], hasMore: false, total: 0);
    return VideoPage(items: [for (var i = 0; i < 12; i++) item(100 + (page - 1) * 12 + i)], hasMore: page < 3, total: 36);
  }

  @override
  Future<VideoDetail> detail(String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final detail = VideoDetail(item: item(int.tryParse(key.replaceFirst('fixture', '')) ?? 0))
      ..tags = ['sample', 'harbor', 'evening']
      ..categories = [VideoCategory(id: '1', name: 'Scenery')];
    // The short film bundled for the home scene stands in for a stream (as on iOS), copied out once so the player can open it.
    final film = await _film();
    if (film != null) detail.streams = [VideoStream(kind: VideoStreamKind.mp4, height: 720, width: 1280, url: film)];
    return detail;
  }

  String? _filmPath;
  Future<String?> _film() async {
    if (_filmPath != null) return _filmPath;
    try {
      final data = await rootBundle.load('assets/home/home_loop.mp4');
      final file = File('${Directory.systemTemp.path}/chat-fixture-film.mp4');
      await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      return _filmPath = file.uri.toString();
    } on Object {
      return null;
    }
  }

  @override
  Future<void> forget(String key) async {}

  @override
  Future<void> forgetLists() async {}
  @override
  Future<List<VideoItem>> related(VideoDetail detail) async => [];
  @override
  Future<List<VideoStream>> files(VideoDetail detail) async => [];
  @override
  Future<List<VideoCategory>> categories() async => [];
  @override
  Future<VideoSuggestions> suggestions(String text) async => VideoSuggestions();
  @override
  Future<List<String>> trending() async => [];
  @override
  Future<VideoPerson> profile(VideoPerson person) async => person;
  @override
  Map<String, String> get playbackHeaders => const {};
}
