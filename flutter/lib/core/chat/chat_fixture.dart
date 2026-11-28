import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kReleaseMode;

import 'chat_client.dart';
import 'chat_store.dart';

/// Debug launch flags for the chatbots, so screens can be checked without the real server or any model call, as
/// `ChatUITestSupport` does on iOS:
/// - `--dart-define=TEGNAL_CHAT_FIXTURE=all`: everything is canned (registering, the invite code `fixture`, the bots,
///   one of which is a tester bot, answers replayed as SSE).
/// - `TEGNAL_CHAT_FIXTURE=chat`: registering, the code and the bot list go to the server (`TEGNAL_CHAT_BASE=…`, e.g.
///   `wrangler dev`); only `/v1/chat` is canned.
/// - `TEGNAL_CHAT_UNLOCKED=true` starts with the code entered; `TEGNAL_CHAT_NOTICE_ACCEPTED=true` skips the notice.
/// The fixture keeps its token in memory and its files in a temporary folder that starts empty each launch.
abstract final class ChatFixture {
  static const _mode = String.fromEnvironment('TEGNAL_CHAT_FIXTURE');
  static const _unlocked = bool.fromEnvironment('TEGNAL_CHAT_UNLOCKED');
  static const _noticeAccepted = bool.fromEnvironment('TEGNAL_CHAT_NOTICE_ACCEPTED');

  static String? get mode => kReleaseMode || _mode.isEmpty ? null : (_mode == 'on' ? 'all' : _mode);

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
    final transport = ChatFixtureTransport(cannedEverything: mode == 'all')..unlocked = _unlocked;
    return ChatStore(
      client: ChatClient(transport: transport),
      credentials: MemoryChatCredentials(device: '00000000-0000-4000-8000-000000000001'),
      disk: disk,
    );
  }
}

/// Replays canned answers. The chat answer depends on the last message: an exercise first, pictures after a finished
/// exercise, choices after a skipped one.
class ChatFixtureTransport implements ChatTransport {
  ChatFixtureTransport({required this.cannedEverything, ChatTransport? network}) : _network = network ?? HttpChatTransport();
  final bool cannedEverything;
  final ChatTransport _network;
  bool unlocked = false;

  /// Time between pieces, so streaming shows; tests make it zero.
  Duration pace = const Duration(milliseconds: 25);

  static String bots({required bool unlocked}) =>
      '''
{"access": "code", "unlocked": $unlocked, "dailyLimit": 60, "remaining": 4, "notice": {"ko": "베타 테스트 중입니다. 의견은 디스코드로 보내 주세요.", "en": "This is a beta. Send feedback on Discord.", "ja": "ベータテスト中です。ご意見はDiscordへ。"},
 "bots": [
  {"id": "croquis-coach", "revision": 1, "order": 10, "name": {"ko": "크로키 코치", "en": "Croquis Coach", "ja": "クロッキーコーチ"},
   "summary": {"ko": "약점을 말하면 과제를 내 줘요", "en": "Tell it what feels weak and get an exercise", "ja": "苦手を話すと課題を出してくれます"},
   "greeting": {"ko": "안녕하세요! 요즘 그림에서 어떤 점이 아쉬운가요?", "en": "Hi! What has been bothering you in your drawings lately?", "ja": "こんにちは！最近の絵で気になるところはありますか？"},
   "safe": true, "color": "8E5CF6", "product": null, "minBuild": {"ios": 1, "android": 1}, "capabilities": ["exercise", "images", "choices"], "futureField": true},
  {"id": "pose-mentor", "revision": 1, "order": 20, "name": {"ko": "포즈 멘토", "en": "Pose Mentor", "ja": "ポーズメンター"},
   "summary": {"ko": "보석으로 여는 챗봇", "en": "A chatbot opened with gems", "ja": "ジェムで開くチャットボット"},
   "safe": true, "color": "0A84FF", "product": "chatbot.pose-mentor", "capabilities": ["choices"]},
  {"id": "voice-tutor", "revision": 1, "order": 30, "name": "Voice Tutor", "summary": {"ko": "다음 버전에서 쓸 수 있어요", "en": "Needs a newer app"},
   "safe": true, "color": "E8743B", "product": null, "capabilities": ["voice"]},
$characters${unlocked ? tester : ''}
 ]}''';

  /// Two character bots shaped like imported ones (§7): starts, pictures, a long introduction, `{{user}}`. Invented text.
  static const characters = r'''
  {"id": "cafe-haru", "revision": 1, "order": 5, "safe": true, "color": "D9822B", "product": null, "capabilities": [],
   "name": {"ko": "카페 하루", "en": "Cafe Haru", "ja": "カフェ・ハル"},
   "summary": {"ko": "골목 카페의 수다쟁이 바리스타", "en": "The chatty barista of a back-street cafe"},
   "description": "골목 끝 작은 카페의 바리스타 **하루**와 이야기해요.\n\n- 메뉴를 추천받거나\n- 오늘 있었던 일을 털어놓아도 좋아요\n\n> 비 오는 날엔 창가 자리가 비어 있어요.",
   "hashtags": ["일상", "카페", "힐링"], "userName": "손님", "avatar": "https://fixture.invalid/chat/cover-haru.png",
   "images": [{"name": "웃음", "url": "https://fixture.invalid/chat/smile.png"}, {"name": "라테", "url": "https://fixture.invalid/chat/latte.png"}],
   "starts": [{"id": "rainy", "title": "비 오는 오후", "situation": "비 오는 오후, {{user}}는 늘 가던 골목 카페의 문을 연다. 종소리가 작게 울린다.",
               "message": "어, {{user}} 왔네! 오늘은 따뜻한 걸로 줄까?", "guide": "하루와 편하게 이야기해 보세요. 메뉴를 물어봐도 좋아요.",
               "suggestions": ["따뜻한 라테 주세요", "오늘 추천 메뉴는 뭐야?"]}]},
  {"id": "star-academy", "revision": 1, "order": 6, "safe": true, "color": "3D6FD6", "product": null, "capabilities": [],
   "name": {"ko": "별빛 아카데미", "en": "Starlight Academy"},
   "summary": {"ko": "직접 이끄는 마법 학교 이야기", "en": "A magic-school story you steer"},
   "description": "## 인터랙티브 웹소설\n\n\"이어서\"를 보내면 이야기가 계속돼요. 원하는 전개를 짧게 적으면 그쪽으로 흘러가요.\n\n1. 입학식에서 시작하거나\n2. 기숙사 첫날 밤에서 시작할 수 있어요",
   "hashtags": ["판타지", "학원", "웹소설"], "userName": "당신",
   "starts": [
     {"id": "ceremony", "title": "입학식", "situation": "별빛 아카데미 입학식 날. {{user}}는 마력 측정에서 가장 낮은 등급을 받았다.",
      "message": "```\n이름: {{user}}\n등급: F\n장소: 대강당\n```\n강당이 술렁인다. 누군가 웃음을 참지 못한다.", "guide": "\"이어서\"를 보내면 다음 장면으로 넘어가요.", "suggestions": ["이어서"]},
     {"id": "dorm", "title": "기숙사 첫날", "situation": "입학 첫날 밤, {{user}}는 낡은 기숙사 방에서 짐을 푼다.",
      "message": "창밖으로 별이 쏟아진다. 문 너머에서 발소리가 멈춘다.", "guide": "", "suggestions": ["문을 열어 본다", "이어서"]}]}''';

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
      if (code == 'fixture') {
        unlocked = true;
      } else if (code != null) {
        return (403, utf8.encode('{"error":"code"}'));
      }
      return (200, utf8.encode('{"token":"fixture-token","unlocked":$unlocked}'));
    }
    if (path.endsWith('/v1/bots')) return (200, utf8.encode(bots(unlocked: unlocked)));
    return (404, utf8.encode('{"error":"not_found"}'));
  }

  @override
  Future<(int, Stream<List<int>>)> stream(ChatHttpRequest request) async {
    if (!request.url.path.endsWith('/v1/chat')) return _network.stream(request);
    final body = jsonDecode(utf8.decode(request.body ?? const [])) as Map<String, Object?>;
    final bot = body['bot'];
    if (bot == 'sketch-buddy' && !unlocked) {
      // A tester bot on a device without the code.
      return (403, Stream<List<int>>.value(utf8.encode('{"error":"code"}')));
    }
    final korean = body['locale'] == 'ko';
    final messages = body['messages'] as List;
    final last = messages.last as Map;
    final results = (last['results'] as List?)?.cast<String>() ?? const [];
    if (bot == 'cafe-haru' || bot == 'star-academy') return (200, _replay(characterAnswer(bot as String), size: 19, delay: 400));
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
    if (results.contains('completed')) {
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
    events.add(('done', '{"remaining":3,"stop":"end_turn"}'));
    return (200, _replay(events.map((event) => 'event: ${event.$1}\ndata: ${event.$2}\n\n').join(), size: 23, delay: 500));
  }

  /// Character answers: Markdown, a picture tag split across pieces, and a status window in a code block.
  static String characterAnswer(String bot) {
    final events = <(String, String)>[];
    void text(String value) {
      final runes = value.runes.toList();
      for (var i = 0; i < runes.length; i += 5) {
        events.add(('text', jsonEncode({'delta': String.fromCharCodes(runes.sublist(i, i + 5 > runes.length ? runes.length : i + 5))})));
      }
    }

    if (bot == 'cafe-haru') {
      text('*컵을 내려놓으며* 여기, 따뜻한 라테!\n<img name="라테">\n오늘은 **우유 거품**을 조금 더 올렸어. 맛있으면 웃어 줘.\n<img name="없는 그림">');
    } else {
      text(
        '## 제2장. 측정의 날\n\n강당 안이 조용해진다. 교수가 수정구를 들어 올린다.\n\n> "다음, 앞으로."\n\n발걸음이 무겁다. 사람들의 시선이 꽂힌다.\n\n- 수정구가 희미하게 빛난다\n- 누군가 숨을 삼킨다\n\n```\n[상태]\n이름: 당신\n마력: ??? (측정 불가)\n호감도: 에이린 +3\n```',
      );
    }
    events.add(('done', '{"remaining":3,"stop":"end_turn"}'));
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
