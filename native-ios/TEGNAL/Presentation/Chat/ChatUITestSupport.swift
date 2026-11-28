#if DEBUG
import Foundation

/// Debug launch arguments for the chatbots, so screens can be checked without the real server or any model call:
/// - `--chat-fixture`: everything is canned (registering, the invite code `fixture`, four bots one of which is a tester
///   bot, answers replayed as SSE).
/// - `--chat-fixture=chat`: registering, the code and the bot list go to the server (`--chat-base=…`, e.g. `wrangler dev`);
///   only `/v1/chat` is canned.
/// - `--chat-unlocked` starts with the code entered; `--chat-notice-accepted` skips the notice.
/// The fixture keeps its token in memory and its files in a temporary folder that starts empty each launch.
enum ChatUITestSupport {
    static var mode: String? {
        ProcessInfo.processInfo.arguments.first { $0 == "--chat-fixture" || $0.hasPrefix("--chat-fixture=") }.map { $0 == "--chat-fixture" ? "all" : String($0.dropFirst(15)) }
    }

    @MainActor static func store() -> ChatStore? {
        guard let mode else { return nil }
        let arguments = ProcessInfo.processInfo.arguments
        let folder = FileManager.default.temporaryDirectory.appending(path: "ChatFixture", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        let disk = ChatDisk(directory: folder)
        if arguments.contains("--chat-notice-accepted") { var state = disk.state(); state.noticeAccepted = true; disk.save(state) }
        let credentials = ChatMemoryCredentials(device: "00000000-0000-4000-8000-000000000001")
        let transport = ChatFixtureTransport(cannedEverything: mode == "all")
        transport.device.unlocked = arguments.contains("--chat-unlocked")
        return ChatStore(client: ChatClient(transport: transport), credentials: credentials, disk: disk)
    }
}

/// Replays canned answers. The chat answer depends on the last message: an exercise first, pictures after a finished
/// exercise, choices after a skipped one.
struct ChatFixtureTransport: ChatTransport {
    final class Device: @unchecked Sendable { var unlocked = false }
    var cannedEverything: Bool
    let device = Device()
    private let network = URLSessionChatTransport()

    static func bots(unlocked: Bool) -> String { """
        {"access": "code", "unlocked": \(unlocked), "dailyLimit": 60, "remaining": 4, "notice": {"ko": "베타 테스트 중입니다. 의견은 디스코드로 보내 주세요.", "en": "This is a beta. Send feedback on Discord.", "ja": "ベータテスト中です。ご意見はDiscordへ。"},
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
        \(characters)\(unlocked ? tester : "")
         ]}
        """ }
    /// Two character bots shaped like imported ones (§7): starts, pictures, a long introduction, `{{user}}`. Invented text.
    static let characters = #"""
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
              "message": "창밖으로 별이 쏟아진다. 문 너머에서 발소리가 멈춘다.", "guide": "", "suggestions": ["문을 열어 본다", "이어서"]}]}
        """#
    static let tester = """
        ,
          {"id": "sketch-buddy", "revision": 1, "order": 40, "safe": false, "name": {"ko": "스케치 친구", "en": "Sketch Buddy", "ja": "スケッチ仲間"},
           "summary": {"ko": "테스터용 대화 챗봇", "en": "A chatbot for testers", "ja": "テスター向けのチャットボット"},
           "greeting": {"ko": "안녕! 오늘은 뭘 그렸어?", "en": "Hi! What did you draw today?"}, "color": "2F9E62", "product": null, "capabilities": ["choices"]}
        """

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard cannedEverything else { return try await network.data(for: request) }
        try await Task.sleep(for: .milliseconds(300))
        let path = request.url?.path ?? ""
        if path.hasSuffix("/v1/redeem") {
            struct Body: Decodable { var code: String? }
            let code = request.httpBody.flatMap { try? JSONDecoder().decode(Body.self, from: $0) }?.code?.trimmingCharacters(in: .whitespaces).lowercased()
            if code == "fixture" { device.unlocked = true }
            else if code != nil { return (Data(#"{"error":"code"}"#.utf8), Self.response(request, 403)) }
            return (Data(#"{"token":"fixture-token","unlocked":\#(device.unlocked)}"#.utf8), Self.response(request, 200))
        }
        if path.hasSuffix("/v1/bots") { return (Data(Self.bots(unlocked: device.unlocked).utf8), Self.response(request, 200)) }
        return (Data(#"{"error":"not_found"}"#.utf8), Self.response(request, 404))
    }

    func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        guard request.url?.path.hasSuffix("/v1/chat") == true else { return try await network.stream(for: request) }
        struct Body: Decodable {
            struct Message: Decodable { var role: String; var text: String; var results: [String]? }
            var bot: String; var locale: String; var messages: [Message]
        }
        let body = request.httpBody.flatMap { try? JSONDecoder().decode(Body.self, from: $0) }
        if body?.bot == "sketch-buddy", !device.unlocked {
            // A tester bot on a device without the code.
            let error = AsyncThrowingStream<Data, Error> { $0.yield(Data(#"{"error":"code"}"#.utf8)); $0.finish() }
            return (Self.response(request, 403), error)
        }
        let korean = body?.locale == "ko"
        let results = body?.messages.last?.results ?? []
        if let bot = body?.bot, ["cafe-haru", "star-academy"].contains(bot) {
            return (Self.response(request, 200), Self.replay(Self.characterAnswer(bot: bot), in: request))
        }
        var events: [(String, String)] = []
        func text(_ value: String) {
            // Split mid-word, as the model streams.
            var rest = Substring(value)
            while !rest.isEmpty { let piece = rest.prefix(7); rest = rest.dropFirst(7); events.append(("text", Self.json(["delta": String(piece)]))) }
        }
        if results.contains("completed") {
            text(korean ? "잘했어요! **명암 단계**가 한결 또렷해졌을 거예요. 참고로 역광 사진 몇 장을 볼까요?" : "Well done! Your **value steps** should read more clearly now. Here are a few backlit pictures.")
            events.append(("tool", #"{"name":"images","input":{"tags":["backlighting","solo"],"caption":"\#(korean ? "역광에서 명암 보기" : "Values in backlight")"}}"#))
            events.append(("tool", Self.choices(korean ? ["어려웠어요", "쉬웠어요"] : ["It was hard", "It was easy"])))
        } else if let last = body?.messages.last?.text, last.contains("쉬운") || last.lowercased().contains("easier") {
            text(korean ? "좋아요. 가볍게 한 장만 그려 봐요." : "Sure. Just one quick drawing.")
            events.append(("tool", #"{"name":"exercise","input":{"title":"\#(korean ? "30초 동세 한 장" : "One 30-second gesture")","instruction":"\#(korean ? "선 몇 개로 몸의 흐름만 잡아 보세요." : "Catch the body's flow in a few lines.")","tags":["solo","dynamic_pose"],"goal":{"kind":"count","value":1}}}"#))
        } else if results.contains("skipped") {
            text(korean ? "괜찮아요. 다른 방향으로 해 볼까요?" : "No problem. Shall we try another way?")
            events.append(("tool", Self.choices(korean ? ["짧은 동세 크로키", "손 그리기"] : ["Quick gesture drawings", "Hands"])))
        } else {
            text(korean ? "그럼 명암을 세 단계로 나눠 보는 연습부터 해 볼까요? 밝은 면, 중간, 그림자만 남기고 나머지는 생략해요."
                        : "Let's start by splitting values into three steps: light, middle and shadow. Leave everything else out.")
            events.append(("tool", #"{"name":"exercise","input":{"title":"\#(korean ? "명암 3단계 크로키" : "Three-value croquis")","instruction":"\#(korean ? "참고 이미지 한 장을 골라 밝은 면·중간·그림자 세 톤으로만 칠해 보세요." : "Pick one reference and shade it with three tones only: light, middle and shadow.")","tags":["solo","monochrome","chiaroscuro"],"goal":{"kind":"time","value":300}}}"#))
            events.append(("tool", Self.choices(korean ? ["시작할게요", "더 쉬운 과제"] : ["I'll start", "Something easier"])))
        }
        events.append(("done", #"{"remaining":3,"stop":"end_turn"}"#))
        let wire = events.map { "event: \($0.0)\ndata: \($0.1)\n\n" }.joined()
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                let bytes = Array(wire.utf8)
                var index = 0
                try? await Task.sleep(for: .milliseconds(500))
                while index < bytes.count {
                    // Pieces of odd sizes, cutting lines and characters, as a network does.
                    let end = min(bytes.count, index + 23)
                    continuation.yield(Data(bytes[index..<end])); index = end
                    try? await Task.sleep(for: .milliseconds(25))
                    if Task.isCancelled { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (Self.response(request, 200), stream)
    }

    /// Character answers: Markdown, a picture tag split across pieces, and a status window in a code block.
    static func characterAnswer(bot: String) -> String {
        var events: [(String, String)] = []
        func text(_ value: String) {
            var rest = Substring(value)
            while !rest.isEmpty { let piece = rest.prefix(5); rest = rest.dropFirst(5); events.append(("text", json(["delta": String(piece)]))) }
        }
        if bot == "cafe-haru" {
            text("*컵을 내려놓으며* 여기, 따뜻한 라테!\n<img name=\"라테\">\n오늘은 **우유 거품**을 조금 더 올렸어. 맛있으면 웃어 줘.\n<img name=\"없는 그림\">")
        } else {
            text("## 제2장. 측정의 날\n\n강당 안이 조용해진다. 교수가 수정구를 들어 올린다.\n\n> \"다음, 앞으로.\"\n\n발걸음이 무겁다. 사람들의 시선이 꽂힌다.\n\n- 수정구가 희미하게 빛난다\n- 누군가 숨을 삼킨다\n\n```\n[상태]\n이름: 당신\n마력: ??? (측정 불가)\n호감도: 에이린 +3\n```")
        }
        events.append(("done", #"{"remaining":3,"stop":"end_turn"}"#))
        return events.map { "event: \($0.0)\ndata: \($0.1)\n\n" }.joined()
    }

    private static func replay(_ wire: String, in request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                let bytes = Array(wire.utf8)
                var index = 0
                try? await Task.sleep(for: .milliseconds(400))
                while index < bytes.count {
                    let end = min(bytes.count, index + 19)
                    continuation.yield(Data(bytes[index..<end])); index = end
                    try? await Task.sleep(for: .milliseconds(30))
                    if Task.isCancelled { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func choices(_ options: [String]) -> String { #"{"name":"choices","input":{"options":"# + json(options) + "}}" }
    private static func json(_ value: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: value)) ?? Data("null".utf8), as: UTF8.self)
    }
    private static func response(_ request: URLRequest, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url ?? ChatEndpoint.production, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
    }
}
#endif
