#if DEBUG
import Foundation

/// Debug launch arguments for the chatbots, so screens can be checked without the real server or any model call:
/// - `--chat-fixture`: everything is canned (registering, codes, the bots, credits, answers replayed as SSE).
///   Codes: `fixture` (tier 베타 테스터), `review` (tier 앱 심사), `coupon` (10,000 bonus credits once, for six months), `expired`.
/// - `--chat-fixture=chat`: registering, codes and the bot list go to the server (`--chat-base=…`, e.g. `wrangler dev`);
///   only `/v1/chat` is canned.
/// - `--chat-unlocked` starts with the tester tier; `--chat-notice-accepted` skips the notice; `--chat-low-credits` starts
///   with 50 credits left this week (enough only for the cheapest picks); `--chat-closed` lists the bots with the beta paused; `--chat-threads` starts with several conversations, one of them in
///   the old one-per-bot file (so the migration runs), one ending in a cut-off answer, and one with the coach's video cards and
///   a finished video exercise (§11.2; shown as unavailable when video mode cannot be used).
/// - Video mode (§11.2): add `--video-ui-test` (made-up videos, a made-up website connected). The coach here has the exercise
///   card but not `videos` (video cards). A message with "영상" or "video" then gets an exercise with reference images and
///   reference videos, one with "영상만" or "only video" an exercise with reference videos alone — when the app says it supports
///   videos; without that, an exercise with reference images.
/// The fixture keeps its token in memory and its files in a temporary folder that starts empty each launch.
enum ChatUITestSupport {
    static var mode: String? {
        ProcessInfo.processInfo.arguments.first { $0 == "--chat-fixture" || $0.hasPrefix("--chat-fixture=") }.map { $0 == "--chat-fixture" ? "all" : String($0.dropFirst(15)) }
    }

    /// `--chat-draft=a|b|c`: the message field is filled with these, one after another (the simulator takes no typing).
    @MainActor private static var drafts: [String] = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--chat-draft=") }
        .map { String($0.dropFirst(13)).components(separatedBy: "|").filter { !$0.isEmpty } } ?? []
    @MainActor static func nextDraft() -> String? { drafts.isEmpty ? nil : drafts.removeFirst() }
    /// `--chat-code-draft=coupon`: the code field starts with this (fixture codes only; it shows on screen).
    static var codeDraft: String? { ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--chat-code-draft=") }.map { String($0.dropFirst(18)) } }
    /// `TEGNAL_CHAT_CODE` in the environment: redeemed once at launch without ever being shown (for live checks with a
    /// real code, which must not appear on screen or in logs).
    @MainActor static func redeemHidden(_ store: ChatStore) {
        guard let code = ProcessInfo.processInfo.environment["TEGNAL_CHAT_CODE"], !code.isEmpty else { return }
        Task { await store.redeem(code: code) }
    }

    @MainActor static func store() -> ChatStore? {
        guard let mode else { return nil }
        let arguments = ProcessInfo.processInfo.arguments
        let folder = FileManager.default.temporaryDirectory.appending(path: "ChatFixture", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        let disk = ChatDisk(directory: folder)
        if arguments.contains("--chat-notice-accepted") { var state = disk.state(); state.noticeAccepted = true; disk.save(state) }
        if arguments.contains("--chat-threads") { seed(disk) }
        let credentials = ChatMemoryCredentials(device: "00000000-0000-4000-8000-000000000001")
        let transport = ChatFixtureTransport(cannedEverything: mode == "all")
        if arguments.contains("--chat-unlocked") { transport.device.setTier("베타 테스터", weekly: 5000) }
        if arguments.contains("--chat-low-credits") { transport.device.weeklyLeft = 50 }
        if arguments.contains("--chat-closed") { transport.device.access = "closed" }
        let pet = petStage
        if pet != nil, let data = ChatFixtureTransport.bots(transport.device).data(using: .utf8),
           let list = try? JSONDecoder().decode(ChatBotList.self, from: data) {
            disk.save(list)
        }
        let petThread = pet != nil ? seedPet(disk) : nil
        let store = ChatStore(client: ChatClient(transport: transport), credentials: credentials, disk: disk)
        if let pet, let petThread {
            // After the app has set where Image Mode is, so her task opens there as it does for a real answer.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.5))
                store.playForFixture(petThread)
                if pet == "open" || pet == "replies" { ChatPetSession.shared.open = true }
                if pet == "replies" {
                    try? await Task.sleep(for: .seconds(1))
                    store.finishRun(completed: true)
                }
                if pet == "chat" { store.present(petThread) }
            }
        }
        return store
    }

    /// `--chat-pet[=open|replies|chat]`: the censor-holding character (`pet-fixture`, the published character's poses) sits
    /// on the screen with a running task, its panel open, the answers after Done, or over her conversation.
    /// Use with `--booru-ui-test` so Image Mode has pictures without a site.
    static var petStage: String? {
        ProcessInfo.processInfo.arguments.first { $0 == "--chat-pet" || $0.hasPrefix("--chat-pet=") }
            .map { $0 == "--chat-pet" ? "library" : String($0.dropFirst(11)) }
    }

    /// Her conversation: a greeting with a timed task in it.
    private static func seedPet(_ disk: ChatDisk) -> UUID {
        let id = UUID()
        let messages = [
            ChatMessage(role: .user, text: "시작할게", date: Date().addingTimeInterval(-60)),
            ChatMessage(role: .assistant, text: "후후, 왔네. 이번엔 **2분**이야. 내가 고른 그림만 보고 있어. 다 보면 말 걸어.", tools: [
                ChatToolCall(name: "exercise", input: .object([
                    "title": .string("2분 동안 보기"), "instruction": .string("창 안만 보기."), "tags": .array([.string("solo")]),
                    "goal": .object(["kind": .string("time"), "value": .number(120)])])),
            ], date: Date().addingTimeInterval(-50)),
        ]
        disk.save(messages, thread: id)
        let preview = ChatThread.preview(messages)
        disk.save([ChatThread(id: id, bot: "pet-fixture", created: messages[0].date, updated: messages[1].date,
                              count: messages.count, preview: preview.text, previewMine: preview.mine)])
        return id
    }

    /// Several conversations: the coach's in the old file, the others in the new store, at different times.
    private static func seed(_ disk: ChatDisk) {
        let hour: TimeInterval = 3600
        func at(_ ago: TimeInterval) -> Date { Date().addingTimeInterval(-ago) }
        disk.saveLegacy([
            ChatMessage(role: .user, text: "손이 너무 어려워요", date: at(30 * hour)),
            ChatMessage(role: .assistant, text: "손은 상자 두 개로 먼저 잡아 보면 쉬워져요. 손바닥 상자, 손가락 상자!", date: at(30 * hour - 20)),
        ], botID: "croquis-coach")
        var threads: [ChatThread] = []
        func add(_ bot: String, _ messages: [ChatMessage]) {
            let id = UUID()
            disk.save(messages, thread: id)
            let preview = ChatThread.preview(messages)
            threads.append(ChatThread(id: id, bot: bot, created: messages.first?.date ?? Date(), updated: messages.last?.date,
                                      count: messages.count, preview: preview.text, previewMine: preview.mine))
        }
        add("cafe-haru", [
            ChatMessage(role: .assistant, text: "어, {{user}} 왔네! 오늘은 따뜻한 걸로 줄까?", date: at(50 * hour), start: "rainy"),
            ChatMessage(role: .user, text: "응, 라테 한 잔", date: at(50 * hour - 30)),
            ChatMessage(role: .assistant, text: "*컵을 내려놓으며* 여기, 따뜻한 라테! 오늘 하루는 어땠어?", date: at(50 * hour - 40), cost: 46),
        ])
        add("cafe-haru", [
            ChatMessage(role: .assistant, text: "어, {{user}} 왔네! 오늘은 따뜻한 걸로 줄까?", date: at(5 * 24 * hour), start: "rainy"),
            ChatMessage(role: .user, text: "추천 메뉴 있어?", date: at(5 * 24 * hour - 30)),
            ChatMessage(role: .assistant, text: "오늘은 **시나몬 라테**! 비 오는 날엔 이게 최고야.", date: at(5 * 24 * hour - 40), cost: 38),
        ])
        add("star-academy", [
            ChatMessage(role: .assistant, text: "```\n이름: {{user}}\n등급: F\n장소: 대강당\n```\n강당이 술렁인다. 누군가 웃음을 참지 못한다.", date: at(26 * hour), start: "ceremony"),
            ChatMessage(role: .user, text: "이어서", date: at(26 * hour - 30)),
            ChatMessage(role: .assistant, text: "\"다음, 앞으로.\" 교수가 수정구를 들어 올린다.", date: at(26 * hour - 50), cost: 41),
        ])
        add("croquis-coach", [
            ChatMessage(role: .user, text: "영상으로 동세를 보고 싶어요", date: at(3 * hour)),
            ChatMessage(role: .assistant, text: "좋아요. 크로키 영상부터 볼까요?", tools: [
                ChatToolCall(name: "videos", input: .object(["query": .string("figure drawing"), "caption": .string("동세 크로키 영상")])),
                ChatToolCall(name: "exercise", input: .object([
                    "title": .string("영상 보고 30초 크로키"), "instruction": .string("영상을 멈춰 가며 동세선만 잡아 보세요."), "tags": .array([]),
                    "goal": .object(["kind": .string("count"), "value": .number(5)]), "media": .string("video"), "query": .string("figure drawing")]),
                             result: "completed", outcome: ChatExerciseOutcome(completed: true, count: 5, goal: 5)),
            ], date: at(3 * hour - 20)),
        ])
        add("moon-inn", [
            ChatMessage(role: .user, text: "여관 안으로 들어간다", date: at(2 * hour)),
            ChatMessage(role: .assistant, text: ChatFixtureTransport.novelAnswer(first: true), stop: "max_tokens", date: at(2 * hour - 30), cost: 318),
        ])
        disk.save(threads)
    }
}

/// Replays canned answers. The chat answer depends on the last message: an exercise first, pictures after a finished
/// exercise, choices after a skipped one.
struct ChatFixtureTransport: ChatTransport {
    final class Device: @unchecked Sendable {
        var tier = ""
        var weekly = 1000
        var weeklyLeft = 640
        var bonus = 0
        var bonusExpires: Date?
        var coupons: Set<String> = []
        var access = "code"
        /// §12: summaries made (`/v1/compact` calls answered).
        var compactions = 0
        var unlocked: Bool { !tier.isEmpty }
        func setTier(_ label: String, weekly: Int) {
            let used = self.weekly - weeklyLeft
            tier = label; self.weekly = weekly; weeklyLeft = max(0, weekly - used)
        }
        /// The next Monday 00:00 in Korea (§10.1).
        var resetsAt: String {
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
            let next = calendar.nextDate(after: Date(), matching: DateComponents(hour: 0, minute: 0, weekday: 2), matchingPolicy: .nextTime) ?? Date()
            return ChatDate.format(next)
        }
        var credits: String {
            let expiry = bonusExpires.map { "\"" + ChatDate.format($0) + "\"" } ?? "null"
            return #"{"weekly":\#(weekly),"weeklyLeft":\#(weeklyLeft),"bonus":\#(bonus),"resetsAt":"\#(resetsAt)","bonusExpiresAt":\#(expiry)}"#
        }
        func spend(_ cost: Int) {
            let fromWeek = min(weeklyLeft, cost)
            weeklyLeft -= fromWeek
            bonus = max(0, bonus - (cost - fromWeek))
            if bonus == 0 { bonusExpires = nil }
        }
    }
    var cannedEverything: Bool
    let device = Device()
    private let network = URLSessionChatTransport()

    /// §12: the fixture server's window for every bot. A longer request gets the hint to keep the newest half.
    static let window = 8

    /// Estimated credits per message, by model and reasoning (§9.1), as the fixture's server would report them.
    static let costs: [String: [String: Int]] = [
        "claude-haiku-5-5": ["low": 40, "medium": 58, "high": 86],
        "claude-sonnet-5-5": ["low": 150, "medium": 220, "high": 320],
    ]

    static func bots(_ device: Device) -> String { """
        {"access": "\(device.access)", "unlocked": \(device.unlocked), "tier": "\(device.tier)", "credits": \(device.credits),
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
        \(characters),\(novel)\(device.unlocked ? tester : "")\(ChatUITestSupport.petStage != nil ? pet : "")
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
              "message": "창밖으로 별이 쏟아진다. 문 너머에서 발소리가 멈춘다.", "guide": "", "suggestions": ["문을 열어 본다", "이어서"]}]}
        """#
    /// A novel-view bot (§8.3) with two models × three reasoning levels and a costs table (§8.7). Invented text.
    static var novel: String { #"""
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
                       "costs": \#(json(costs))},
           "starts": [{"id": "fog", "title": "안개 낀 밤", "situation": "고갯길에 안개가 내려앉았다. {{user}}는 젖은 망토를 털며 \"달빛 여관\"이라 적힌 낡은 간판 아래에 선다.",
                       "message": "삐걱, 문이 열린다. 카운터 너머의 여주인이 고개를 든다.\n\n“이 시간에 손님이라니. 방은 하나 남았어요.”", "guide": "행동이나 말을 짧게 적어 보세요.", "suggestions": ["방을 달라고 한다", "주변을 둘러본다"]}]}
        """# }
    /// The censor-holding character for `--chat-pet`: invented text, the published character's pose pictures.
    static let pet = #"""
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
                     {"when": "paused", "image": "wait"}, {"when": "staying", "image": "mercy"}, {"when": "playing", "image": "idle"}]}
        """#
    static let tester = """
        ,
          {"id": "sketch-buddy", "revision": 1, "order": 40, "safe": false, "name": {"ko": "스케치 친구", "en": "Sketch Buddy", "ja": "スケッチ仲間"},
           "summary": {"ko": "테스터용 대화 챗봇", "en": "A chatbot for testers", "ja": "テスター向けのチャットボット"},
           "greeting": {"ko": "안녕! 오늘은 뭘 그렸어?", "en": "Hi! What did you draw today?"}, "color": "2F9E62", "product": null, "capabilities": ["choices"]}
        """

    /// Long quoted prose: straight, curly and corner quotes, one nested, a picture, and a status window. The first part stops
    /// inside the status window, as an answer cut by its length limit does.
    static func novelAnswer(first: Bool) -> String {
        if first {
            return """
                여주인은 장부를 덮고 촛대를 집어 든다. 불빛이 흔들리며 벽에 걸린 낡은 지도를 비춘다.

                "고개를 넘어오셨어요? 요즘 그 길로 오는 사람은 드문데." 그녀가 열쇠 꾸러미를 흔든다. "2층 맨 끝 방이에요. 창문은 꼭 닫아 두세요."

                <img name="등불">

                복도 끝에서 누군가 낮게 웃는다. 여주인의 눈썹이 잠깐 움직인다.

                “신경 쓰지 마세요. 단골이에요. 저 사람 말로는 「안개가 짙은 밤엔 『그분』이 내려온다」나 뭐라나.” 그녀는 대수롭지 않다는 듯 어깨를 으쓱한다.

                계단은 한 칸 오를 때마다 다른 소리를 낸다. 방문 앞에 서자 안쪽에서 희미한 온기가 느껴진다.

                ```
                [상태]
                장소: 달빛 여관 2층
                시간: 자정 무렵
                소지품: 젖은 망토, 열쇠
                """
        }
        return """
            호감도: 여주인 +1
            ```

            "이 방, 생각보다 따뜻하네." 혼잣말이 방 안에 오래 머문다.
            """
    }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard cannedEverything else { return try await network.data(for: request) }
        try await Task.sleep(for: .milliseconds(300))
        let path = request.url?.path ?? ""
        if path.hasSuffix("/v1/redeem") {
            struct Body: Decodable { var code: String? }
            let code = request.httpBody.flatMap { try? JSONDecoder().decode(Body.self, from: $0) }?.code?.trimmingCharacters(in: .whitespaces).lowercased()
            var kind = "null", granted = "null"
            switch code {
            case nil: break
            case "fixture": device.setTier("베타 테스터", weekly: 5000); kind = #""tier""#
            case "review": device.setTier("앱 심사", weekly: 20000); kind = #""tier""#
            case "coupon":
                guard device.coupons.insert("coupon").inserted else { return (Data(#"{"error":"used"}"#.utf8), Self.response(request, 403)) }
                device.bonus += 10000; kind = #""coupon""#; granted = "10000"
                device.bonusExpires = Calendar.current.date(byAdding: .month, value: 6, to: Date())
            case "expired": return (Data(#"{"error":"expired"}"#.utf8), Self.response(request, 403))
            default: return (Data(#"{"error":"code"}"#.utf8), Self.response(request, 403))
            }
            let body = #"{"token":"fixture-token","unlocked":\#(device.unlocked),"tier":"\#(device.tier)","kind":\#(kind),"granted":\#(granted),"credits":\#(device.credits),"expiresAt":\#(device.bonusExpires.map { "\"" + ChatDate.format($0) + "\"" } ?? "null")}"#
            return (Data(body.utf8), Self.response(request, 200))
        }
        if path.hasSuffix("/v1/bots") { return (Data(Self.bots(device).utf8), Self.response(request, 200)) }
        if path.hasSuffix("/v1/compact") {
            // §12: a canned summary that says what it folded (no model), charged like an answer.
            struct Body: Decodable { struct Message: Decodable { var role: String }; var summary: [String: String]?; var messages: [Message] }
            let body = request.httpBody.flatMap { try? JSONDecoder().decode(Body.self, from: $0) }
            device.compactions += 1
            device.spend(2)
            let text = "Fixture summary #\(device.compactions): \(body?.messages.count ?? 0) messages" + (body?.summary == nil ? "" : " and the earlier summary")
            return (Data(#"{"summary":{"text":"\#(text)"},"cost":2,"credits":\#(device.credits)}"#.utf8), Self.response(request, 200))
        }
        if path.hasSuffix("/v1/assist") { return Self.assist(request, device) }
        return (Data(#"{"error":"not_found"}"#.utf8), Self.response(request, 404))
    }

    /// §15: a canned Settings Assistant (no model), charged 3 credits an answer. "light" switches to the light theme,
    /// "right to left" turns on right-to-left reading; anything else points at the Viewer page.
    static func assist(_ request: URLRequest, _ device: Device) -> (Data, HTTPURLResponse) {
        struct Body: Decodable { struct Message: Decodable { var role: String; var text: String }; var messages: [Message] }
        guard let body = request.httpBody.flatMap({ try? JSONDecoder().decode(Body.self, from: $0) }), let last = body.messages.last?.text.lowercased() else {
            return (Data(#"{"error":"request"}"#.utf8), response(request, 400))
        }
        guard device.weeklyLeft + device.bonus >= 3 else { return (Data(#"{"error":"credits"}"#.utf8), response(request, 429)) }
        device.spend(3)
        let change: (id: String, value: String, text: String)? =
            ["light", "밝은", "ライト"].contains(where: last.contains) ? ("appearance.theme", "light", "Switched to the light theme.")
            : ["right to left", "오른쪽", "右"].contains(where: last.contains) ? ("reader.rtl", "on", "Pages now read right to left.") : nil
        let tool = change.map { #"{"name":"change_settings","input":{"changes":[{"id":"\#($0.id)","value":"\#($0.value)"}]}}"# }
            ?? #"{"name":"open_page","input":{"page":"viewer"}}"#
        let text = change?.text ?? "You'll find that on the Viewer page."
        return (Data(#"{"text":"\#(text)","tools":[\#(tool)],"stop":"tool_use","cost":3,"credits":\#(device.credits)}"#.utf8), response(request, 200))
    }

    func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        guard request.url?.path.hasSuffix("/v1/chat") == true else { return try await network.stream(for: request) }
        struct Body: Decodable {
            struct Message: Decodable { var role: String; var text: String; var results: [String]? }
            var bot: String; var locale: String; var messages: [Message]; var model: String?; var effort: String?; var supports: [String]?
        }
        let body = request.httpBody.flatMap { try? JSONDecoder().decode(Body.self, from: $0) }
        // Credits (§9.1): the estimate must be covered before anything is sent; the actual cost is taken at the end.
        let estimate: Int = {
            switch body?.bot {
            case "moon-inn": return Self.costs[body?.model ?? "claude-sonnet-5-5"]?[body?.effort ?? "medium"] ?? 220
            case "cafe-haru": return (body?.model == "claude-sonnet-5-5") ? 150 : 40
            case "croquis-coach": return 9
            default: return 40
            }
        }()
        if device.weeklyLeft + device.bonus < estimate {
            let error = AsyncThrowingStream<Data, Error> { $0.yield(Data(#"{"error":"credits"}"#.utf8)); $0.finish() }
            return (Self.response(request, 429), error)
        }
        let cost = max(1, estimate + (body?.messages.count ?? 0) % 7 - 3)
        device.spend(cost)
        let hint = (body?.messages.count ?? 0) > Self.window ? #","compact":{"keep":\#(Self.window / 2)}"# : ""
        let done = #"{"stop":"end_turn","cost":\#(cost),"credits":\#(device.credits)\#(hint)}"#
        if body?.bot == "moon-inn" {
            // The first answer stops at its length limit inside the status window; "이어서" finishes it.
            let continuing = body?.messages.last?.text == "이어서"
            let cut = #"{"stop":"max_tokens","cost":\#(cost),"credits":\#(device.credits)\#(hint)}"#
            return (Self.response(request, 200), Self.replay(Self.characterAnswer(Self.novelAnswer(first: !continuing), done: continuing ? done : cut), in: request))
        }
        if body?.bot == "sketch-buddy", !device.unlocked {
            // A tester bot on a device without the code.
            let error = AsyncThrowingStream<Data, Error> { $0.yield(Data(#"{"error":"code"}"#.utf8)); $0.finish() }
            return (Self.response(request, 403), error)
        }
        let korean = body?.locale == "ko"
        let results = body?.messages.last?.results ?? []
        if let bot = body?.bot, ["cafe-haru", "star-academy"].contains(bot) {
            let text = bot == "cafe-haru"
                ? "*컵을 내려놓으며* 여기, 따뜻한 라테!\n<img name=\"라테\">\n오늘은 **우유 거품**을 조금 더 올렸어. 맛있으면 웃어 줘.\n<img name=\"없는 그림\">"
                : "## 제2장. 측정의 날\n\n강당 안이 조용해진다. 교수가 수정구를 들어 올린다.\n\n> \"다음, 앞으로.\"\n\n발걸음이 무겁다. 사람들의 시선이 꽂힌다.\n\n- 수정구가 희미하게 빛난다\n- 누군가 숨을 삼킨다\n\n```\n[상태]\n이름: 당신\n마력: ??? (측정 불가)\n호감도: 에이린 +3\n```"
            return (Self.response(request, 200), Self.replay(Self.characterAnswer(text, done: done), in: request))
        }
        var events: [(String, String)] = []
        func text(_ value: String) {
            // Split mid-word, as the model streams.
            var rest = Substring(value)
            while !rest.isEmpty { let piece = rest.prefix(7); rest = rest.dropFirst(7); events.append(("text", Self.json(["delta": String(piece)]))) }
        }
        let said = body?.messages.last?.text ?? ""
        let wantsVideo = said.contains("영상") || said.lowercased().contains("video")
        let videoOnly = said.contains("영상만") || said.lowercased().contains("only video")
        if wantsVideo, body?.supports?.contains("videos") == true {
            // §11.2: the app said it can show videos now; the exercise carries its own references, no video cards needed.
            text(korean ? "좋아요! 영상을 보면서 동세만 빠르게 잡아 봐요." : "Sure! Catch just the gesture while you watch.")
            let tags = videoOnly ? "[]" : #"["dynamic_pose","solo"]"#
            events.append(("tool", #"{"name":"exercise","input":{"title":"\#(korean ? (videoOnly ? "영상 보고 동세 크로키" : "사진과 영상으로 동세 크로키") : "Gesture drawing from video")","instruction":"\#(korean ? "영상을 멈춰 가며 30초 안에 동세선만 잡아 보세요." : "Pause the video and catch the line of action in 30 seconds.")","tags":\#(tags),"goal":{"kind":"time","value":120},"query":"figure drawing"}}"#))
        } else if wantsVideo {
            // An app that cannot show videos now gets an exercise with pictures, as the server offers it no query.
            text(korean ? "지금은 영상 대신 사진으로 해 봐요." : "Let's use pictures instead for now.")
            events.append(("tool", #"{"name":"exercise","input":{"title":"\#(korean ? "사진으로 동세 크로키" : "Gesture from pictures")","instruction":"","tags":["dynamic_pose","solo"],"goal":{"kind":"time","value":120}}}"#))
        } else if results.contains("completed") {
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
        events.append(("done", done))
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

    /// Character answers as SSE: Markdown, picture tags and status windows, cut into small pieces as the model streams.
    static func characterAnswer(_ value: String, done: String) -> String {
        var events: [(String, String)] = []
        var rest = Substring(value)
        while !rest.isEmpty { let piece = rest.prefix(5); rest = rest.dropFirst(5); events.append(("text", json(["delta": String(piece)]))) }
        events.append(("done", done))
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
    static func json(_ value: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: value)) ?? Data("null".utf8), as: UTF8.self)
    }
    private static func response(_ request: URLRequest, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url ?? ChatEndpoint.production, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
    }
}
#endif
