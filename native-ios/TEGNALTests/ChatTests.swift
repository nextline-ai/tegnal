import XCTest
@testable import TEGNAL

/// AI 챗봇 (beta): the wire format, the stream, the conversation kept on the device, and the exercise played with the
/// roulette's machinery (`docs/features/chatbots.md`). No network: every answer comes from `StubChatTransport`.
@MainActor
final class ChatTests: XCTestCase {

    // MARK: SSE

    func testSSEParserJoinsPiecesOfAnySize() {
        let wire = "event: text\ndata: {\"delta\": \"그럼 \"}\n\nevent: done\r\ndata: {\"remaining\": 57, \"stop\": \"end_turn\"}\r\n\r\n"
        let bytes = Array(wire.utf8)
        var whole = ChatSSEParser()
        let expected = whole.feed(Data(bytes))
        XCTAssertEqual(expected, [.init(event: "text", data: #"{"delta": "그럼 "}"#), .init(event: "done", data: #"{"remaining": 57, "stop": "end_turn"}"#)])
        // Byte by byte: lines, CRLF pairs and the Korean letters are all cut somewhere.
        var parser = ChatSSEParser()
        var events: [ChatSSEEvent] = []
        for byte in bytes { events += parser.feed(Data([byte])) }
        XCTAssertEqual(events, expected)
        // Pieces of 5 bytes.
        parser = ChatSSEParser(); events = []
        for start in stride(from: 0, to: bytes.count, by: 5) { events += parser.feed(Data(bytes[start..<min(bytes.count, start + 5)])) }
        XCTAssertEqual(events, expected)
    }

    func testSSEParserFollowsTheEventStreamRules() {
        var parser = ChatSSEParser()
        let events = parser.feed(": a comment\nevent: text\ndata:first\ndata:  second\nid: 7\nretry: 100\n\ndata: no name\n\nevent: empty\n\n\rdata: cr only\r\r")
        XCTAssertEqual(events, [
            .init(event: "text", data: "first\n second"),
            .init(event: "message", data: "no name"),
            .init(event: "message", data: "cr only"),
        ], "Comments and unknown fields are skipped, data lines join, one leading space goes, and an event with no data is not sent")
        XCTAssertEqual(parser.feed("event: tool\ndata: {}"), [], "Nothing until the blank line")
        XCTAssertEqual(parser.finish(), [], "An unfinished event is dropped at the end")
    }

    func testEventsReadTheirDataAndUnknownOnesAreSkipped() {
        XCTAssertEqual(ChatEvent(.init(event: "text", data: #"{"delta":"a"}"#)), .text("a"))
        XCTAssertEqual(ChatEvent(.init(event: "tool", data: #"{"name":"choices","input":{"options":["a","b"]}}"#)),
                       .tool(name: "choices", input: .object(["options": .array([.string("a"), .string("b")])])))
        XCTAssertEqual(ChatEvent(.init(event: "done", data: #"{"stop":"refusal","cost":318,"credits":{"daily":100,"dailyLeft":95,"bonus":0},"extra":1}"#)),
                       .done(stop: "refusal", cost: 318, credits: ChatCredits(weekly: 100, weeklyLeft: 95, bonus: 0)), "The earlier daily shape still reads")
        XCTAssertEqual(ChatEvent(.init(event: "done", data: #"{"stop":"end_turn","cost":5,"credits":null}"#)), .done(stop: "end_turn", cost: 5, credits: nil),
                       "Credits may be null when the ledger write failed: the last known numbers stay")
        XCTAssertEqual(ChatEvent(.init(event: "done", data: #"{"stop":"max_tokens","cost":"x","credits":{"daily":"y"}}"#)), .done(stop: "max_tokens", cost: nil, credits: ChatCredits(weekly: 0, weeklyLeft: 0, bonus: 0)))
        XCTAssertEqual(ChatEvent(.init(event: "error", data: #"{"error":"upstream"}"#)), .error("upstream"))
        XCTAssertNil(ChatEvent(.init(event: "thinking", data: "{}")), "A later server's event is ignored")
        XCTAssertNil(ChatEvent(.init(event: "text", data: "not json")))
    }

    // MARK: Models

    func testTextPicksTheDeviceLanguageThenEnglishThenKorean() {
        let all = ChatText(values: ["ko": "크로키 코치", "en": "Croquis Coach", "ja": "クロッキーコーチ"])
        XCTAssertEqual(all.resolved("ja"), "クロッキーコーチ")
        XCTAssertEqual(all.resolved("de"), "Croquis Coach")
        XCTAssertEqual(all.resolved("ko-KR"), "크로키 코치")
        XCTAssertEqual(ChatText(values: ["ko": "코치", "ja": "コーチ"]).resolved("fr"), "코치")
        XCTAssertEqual(ChatText(values: ["ja": "コーチ", "zh": "教练"]).resolved("fr"), "コーチ", "Otherwise a fixed order")
        XCTAssertEqual(ChatText("Plain").resolved("ja"), "Plain")
        XCTAssertTrue(ChatText(values: ["ko": "", "en": " "]).isEmpty, "An empty notice shows nothing")
        XCTAssertEqual(ChatText(values: ["ja": "", "en": "Hi"]).resolved("ja"), "Hi", "An empty translation falls back")
    }

    func testBotListReadsLenientlyAndKeepsUnknownFieldsOut() throws {
        let json = """
            {"access": "code", "unlocked": true, "tier": " 베타 테스터 ", "credits": {"weekly": 5000, "weeklyLeft": 4120, "bonus": 300, "resetsAt": "2026-12-06T15:00:00Z", "bonusExpiresAt": "2027-05-30T14:59:59.000Z"}, "notice": {"ko": "", "en": ""}, "later": [1, 2],
             "bots": [
              {"id": "croquis-coach", "revision": 3, "safe": true, "order": 10, "name": {"ko": "크로키 코치", "en": "Croquis Coach"},
               "summary": "Weak points in, exercises out", "avatar": "https://addons.nextline.work/v1/chat/croquis-coach/a.webp",
               "color": "8E5CF6", "product": null, "minBuild": {"ios": 55, "android": 27}, "capabilities": ["exercise", "choices"], "voice": {"id": 1}},
              {"id": "Bad Id", "name": "No"},
              {"id": "no-name"},
              {"id": "odd-fields", "name": "Odd", "color": "purple", "avatar": "http://insecure.example/a.png", "order": 2.5, "product": "", "capabilities": "exercise"},
              {"id": "croquis-coach", "name": "Duplicate"}
             ]}
            """
        let list = try JSONDecoder().decode(ChatBotList.self, from: Data(json.utf8))
        XCTAssertEqual(list.access, .code)
        XCTAssertTrue(list.unlocked)
        XCTAssertEqual(list.tier, "베타 테스터"); XCTAssertEqual(list.credits?.left, 4420)
        XCTAssertEqual(list.credits?.resetsAt, Date(timeIntervalSince1970: 1_796_569_200), "Monday 00:00 in Korea")
        XCTAssertEqual(list.credits?.bonusExpiresAt, Date(timeIntervalSince1970: 1_811_689_199), "Fractions allowed")
        XCTAssertEqual(list.notice?.isEmpty, true)
        XCTAssertEqual(list.bots.map(\.id), ["croquis-coach", "odd-fields"], "Malformed and repeated bots are left out")
        let coach = list.bots[0]
        XCTAssertEqual(coach.minBuild?.ios, 55)
        XCTAssertEqual(coach.summary?.resolved("ja"), "Weak points in, exercises out")
        XCTAssertNotNil(coach.avatarURL)
        XCTAssertNil(coach.product)
        XCTAssertTrue(coach.safe)
        let odd = list.bots[1]
        XCTAssertFalse(odd.safe, "A bot that does not say it is safe is a tester bot")
        XCTAssertNil(odd.color); XCTAssertNil(odd.avatarURL, "Only https pictures load"); XCTAssertNil(odd.product)
        XCTAssertEqual(odd.order, 2.5); XCTAssertEqual(odd.capabilities, [])
        // Saved and read back for the offline list.
        let again = try JSONDecoder().decode(ChatBotList.self, from: JSONEncoder().encode(list))
        XCTAssertEqual(again, list)
        let closed = try JSONDecoder().decode(ChatBotList.self, from: Data(#"{"access": "paused", "bots": []}"#.utf8))
        XCTAssertEqual(closed.access, .closed, "An access this app does not know reads as closed")
        XCTAssertFalse(closed.unlocked)
        XCTAssertEqual(closed.tier, "", "No tier: 일반"); XCTAssertNil(closed.credits, "Missing credits stay unknown")
    }

    func testAvailabilityAsksForUpdatesAndGems() {
        var bot = ChatBot(id: "croquis-coach", name: ChatText("Coach"), minBuild: .init(ios: 55, android: 27), capabilities: ["exercise", "choices"])
        XCTAssertEqual(ChatBotAvailability.of(bot, build: 54, owns: { _ in true }), .needsUpdate)
        XCTAssertEqual(ChatBotAvailability.of(bot, build: 55, owns: { _ in false }), .available, "Free without a product")
        bot.capabilities.append("voice")
        XCTAssertEqual(ChatBotAvailability.of(bot, build: 99, owns: { _ in true }), .needsUpdate, "A capability this app lacks")
        bot.capabilities = ["images"]; bot.product = "chatbot.croquis-coach"
        XCTAssertEqual(ChatBotAvailability.of(bot, build: 99, owns: { _ in false }), .locked(product: "chatbot.croquis-coach"))
        XCTAssertEqual(ChatBotAvailability.of(bot, build: 99, owns: { $0 == "chatbot.croquis-coach" }), .available)
    }

    func testAPosePictureFollowsTheCharactersOrder() throws {
        let json = """
        {"id":"dot","name":"도트","images":[{"name":"idle","url":"https://fixture.invalid/idle.jpg"},{"name":"talk","url":"https://fixture.invalid/talk.jpg"}],
         "poses":[{"when":"speaking","image":"talk"},{"image":"","when":"paused"},{"when":"playing","image":"idle"}]}
        """
        let bot = try JSONDecoder().decode(ChatBot.self, from: Data(json.utf8))
        XCTAssertEqual(bot.poses.map(\.when), ["speaking", "playing"], "A pose without a picture is left out")
        XCTAssertEqual(bot.poseImage(matching: ["playing", "speaking"])?.absoluteString, "https://fixture.invalid/talk.jpg")
        XCTAssertEqual(bot.poseImage(matching: ["playing"])?.absoluteString, "https://fixture.invalid/idle.jpg")
        XCTAssertNil(bot.poseImage(matching: ["staying"]))
    }

    func testAPoseMayCarryAFaceCloseUpForTheRoundPicture() throws {
        let json = """
        {"id":"dot","name":"도트","images":[{"name":"idle","url":"https://fixture.invalid/idle.jpg"},{"name":"idle-face","url":"https://fixture.invalid/idle-face.jpg"},
         {"name":"talk","url":"https://fixture.invalid/talk.jpg"}],
         "poses":[{"when":"speaking","image":"talk","face":"missing"},{"when":"playing","image":"idle","face":"idle-face"},{"when":"staying","image":"idle","face":""}]}
        """
        let bot = try JSONDecoder().decode(ChatBot.self, from: Data(json.utf8))
        let playing = try XCTUnwrap(bot.poseFace(matching: ["playing"]))
        XCTAssertEqual(playing.url.absoluteString, "https://fixture.invalid/idle-face.jpg")
        XCTAssertTrue(playing.closeUp)
        let speaking = try XCTUnwrap(bot.poseFace(matching: ["speaking", "playing"]))
        XCTAssertEqual(speaking.url.absoluteString, "https://fixture.invalid/talk.jpg", "A face that is not among her images falls back to the pose")
        XCTAssertFalse(speaking.closeUp, "The pose is cropped to her face")
        XCTAssertNil(bot.poses[2].face, "An empty face is none")
        XCTAssertNil(bot.poseFace(matching: ["paused"]))
        let crop = ChatPetFace.crop(CGSize(width: 832, height: 1216))
        XCTAssertEqual(crop.width, crop.height, "A square for the circle")
        XCTAssertEqual(crop.midX, 416, accuracy: 1)
        XCTAssertLessThan(crop.maxY, 1216 * 0.5, "The upper part, where a standing figure's face is")
    }

    // MARK: Request

    func testRequestPairsToolsWithTheNextUserMessagesResults() throws {
        let exercise = ChatToolCall(name: "exercise", input: Self.exerciseInput, result: "completed")
        let unknown = ChatToolCall(name: "sticker", input: .object(["id": .number(3)]))
        let history: [ChatMessage] = [
            .init(role: .user, text: "명암이 좀 부족해"),
            .init(role: .assistant, text: "그럼 명암 크로키를 해 볼까요?", tools: [exercise, unknown]),
            .init(role: .user, text: "", results: ["completed", "shown"]),
        ]
        let request = try XCTUnwrap(ChatWireRequest.make(bot: "croquis-coach", locale: "ko", history: history))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(object["bot"] as? String, "croquis-coach")
        XCTAssertEqual(object["locale"] as? String, "ko")
        let messages = try XCTUnwrap(object["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user"])
        XCTAssertNil(messages[0]["tools"]); XCTAssertNil(messages[0]["results"])
        let tools = try XCTUnwrap(messages[1]["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.map { $0["name"] as? String }, ["exercise", "sticker"], "An unknown tool goes back too; the server drops it")
        XCTAssertNil(tools[0]["result"], "What happened on the device travels only as the next message's results")
        let goal = try XCTUnwrap((tools[0]["input"] as? [String: Any])?["goal"] as? [String: Any])
        XCTAssertEqual(goal["value"] as? Int, 300)
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(request), as: UTF8.self).contains(#""value":300"#), "Whole numbers stay integers")
        XCTAssertEqual(messages[2]["results"] as? [String], ["completed", "shown"])
        XCTAssertNil(ChatWireRequest.make(bot: "croquis-coach", locale: "ko", history: Array(history.prefix(2))), "The last message must be the user's")
    }

    func testPendingResultsFollowTheLastAnswersTools() {
        var answer = ChatMessage(role: .assistant, text: "", tools: [
            .init(name: "exercise", input: Self.exerciseInput, result: "skipped"), .init(name: "choices", input: .object([:]))])
        XCTAssertEqual(ChatStore.pendingResults([answer]), ["skipped", "shown"])
        answer.tools = []
        XCTAssertNil(ChatStore.pendingResults([answer]))
        XCTAssertNil(ChatStore.pendingResults([.init(role: .user, text: "hi")]))
    }

    func testLongHistoriesDropTheOldestAndStartOnTheUsersText() throws {
        let long = String(repeating: "가", count: 1990)
        var history: [ChatMessage] = []
        for index in 0..<40 {
            history.append(.init(role: .user, text: index == 0 ? "" : long, results: index == 0 ? ["shown"] : nil))
            history.append(.init(role: .assistant, text: long, tools: [.init(name: "choices", input: .object(["options": .array([.string("a"), .string("b")])]))]))
        }
        history.append(.init(role: .user, text: "", results: ["a"]))
        let request = try XCTUnwrap(ChatWireRequest.make(bot: "croquis-coach", locale: "en", history: history))
        XCTAssertLessThanOrEqual(try JSONEncoder().encode(request).count, ChatWireRequest.maximumBytes)
        XCTAssertLessThan(request.messages.count, history.count)
        XCTAssertEqual(request.messages.first?.role, .user)
        XCTAssertFalse(request.messages.first?.text.isEmpty ?? true)
        XCTAssertNil(request.messages.first?.results, "The first message has no answer before it to pair with")
        XCTAssertEqual(request.messages.last?.results, ["a"])
    }

    // MARK: Errors

    func testErrorCodesMapToTypedErrorsWithMessages() {
        let cases: [(String?, Int, ChatError)] = [
            ("code", 403, .badCode), ("closed", 403, .closed), ("full", 403, .full), ("rate", 429, .rate), ("token", 401, .token),
            ("credits", 429, .credits), ("daily", 429, .credits), ("expired", 403, .expired), ("used", 403, .used), ("budget", 429, .budget), ("bot", 404, .bot), ("request", 400, .request), ("upstream", 502, .upstream),
            (nil, 401, .token), ("new_code", 418, .server(418)), (nil, 500, .server(500)),
        ]
        for (code, status, expected) in cases {
            XCTAssertEqual(ChatError.from(code: code, status: status), expected, code ?? "\(status)")
            XCTAssertFalse(expected.localizedDescription.hasPrefix("chat.error."), "\(expected) has a localized message")
        }
        XCTAssertTrue(ChatError.upstream.retryable); XCTAssertTrue(ChatError.offline.retryable)
        XCTAssertFalse(ChatError.credits.retryable); XCTAssertFalse(ChatError.request.retryable)
    }

    func testClientMapsHTTPErrorsStreamEndingsAndLostConnections() async throws {
        let transport = StubChatTransport()
        let client = ChatClient(base: URL(string: "https://chat.test")!, transport: transport)
        transport.respond = { request in
            XCTAssertEqual(request.url?.path, "/v1/redeem")
            return (403, #"{"error":"code"}"#)
        }
        await assertThrows(.badCode) { _ = try await client.redeem(device: "d", code: "wrong") }
        transport.respond = { _ in (200, #"{"token":"t","unlocked":true,"tier":"베타 테스터","kind":"tier","granted":0,"credits":{"weekly":5000,"weeklyLeft":5000,"bonus":0,"resetsAt":null,"bonusExpiresAt":null}}"#) }
        let registration = try await client.redeem(device: "d", code: "right")
        XCTAssertEqual(registration, .init(token: "t", unlocked: true, tier: "베타 테스터", kind: .tier, granted: 0, credits: .init(weekly: 5000, weeklyLeft: 5000)))
        transport.respond = { _ in (200, #"{"token":"t","unlocked":false,"tier":"","kind":"coupon","granted":10000,"credits":{"weekly":100,"weeklyLeft":90,"bonus":10000,"bonusExpiresAt":"2027-05-30T14:59:59Z"},"expiresAt":"2027-05-30T14:59:59Z"}"#) }
        let coupon = try await client.redeem(device: "d", code: "gift")
        XCTAssertEqual(coupon.kind, .coupon); XCTAssertEqual(coupon.granted, 10000); XCTAssertEqual(coupon.credits?.left, 10090)
        XCTAssertEqual(coupon.expiresAt, Date(timeIntervalSince1970: 1_811_689_199))
        transport.respond = { _ in (403, #"{"error":"used"}"#) }
        await assertThrows(.used) { _ = try await client.redeem(device: "d", code: "gift") }
        transport.respond = { _ in (200, #"{"token":"t"}"#) }
        let older = try await client.redeem(device: "d", code: nil)
        XCTAssertFalse(older.unlocked, "An answer without unlocked reads as not opened")
        XCTAssertNil(older.kind); XCTAssertEqual(older.tier, ""); XCTAssertNil(older.credits)
        transport.respond = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t")
            return (401, #"{"error":"token"}"#)
        }
        await assertThrows(.token) { _ = try await client.bots(token: "t") }
        transport.respond = { _ in throw URLError(.notConnectedToInternet) }
        await assertThrows(.offline) { _ = try await client.bots(token: "t") }

        let request = try XCTUnwrap(ChatWireRequest.make(bot: "croquis-coach", locale: "en", history: [.init(role: .user, text: "hi")]))
        transport.sse = { _ in (429, [#"{"error":"credits"}"#]) }
        await assertThrows(.credits) { for try await _ in client.chat(token: "t", request: request) {} }
        transport.sse = { _ in (403, [#"{"error":"code"}"#]) }
        await assertThrows(.needsCode, "A tester bot on a device without the code") { for try await _ in client.chat(token: "t", request: request) {} }
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"a\"}\n\n", "event: error\ndata: {\"error\":\"upstream\"}\n\n"]) }
        await assertThrows(.upstream) { for try await _ in client.chat(token: "t", request: request) {} }
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"cut\"}\n\n"]) }
        await assertThrows(.upstream, "A body that ends without done was cut off") { for try await _ in client.chat(token: "t", request: request) {} }
        transport.sse = { _ in (200, ["event: text\ndata: {\"de", "lta\":\"a\"}\n\nevent: ping\ndata: {}\n\nevent: done\ndata: {\"stop\":\"end_turn\",\"cost\":4}\n\n"]) }
        var events: [ChatEvent] = []
        for try await event in client.chat(token: "t", request: request) { events.append(event) }
        XCTAssertEqual(events, [.text("a"), .done(stop: "end_turn", cost: 4, credits: nil)])
    }

    // MARK: Store

    func testTheDeviceRegistersItselfAndTheCodeOpensTesterBots() async throws {
        let (store, transport, credentials, _) = makeStore(token: nil)
        XCTAssertFalse(store.registered)
        var codes: [String?] = []
        var unlocked = false
        transport.respond = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Tegnal-Client"), "ios/\(AppNotice.build)", "Every request says its platform and build")
            if request.url?.path == "/v1/bots" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
                let tester = unlocked ? #",{"id":"sketch-buddy","safe":false,"name":"Buddy"}"# : ""
                return (200, #"{"access":"code","unlocked":\#(unlocked),"dailyLimit":60,"remaining":60,"bots":[{"id":"croquis-coach","safe":true,"name":"Coach"}\#(tester)]}"#)
            }
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]
            XCTAssertEqual(body?["device"], credentials.device)
            codes.append(body?["code"])
            if let code = body?["code"] { guard code == "tegnal" else { return (403, #"{"error":"code"}"#) }; unlocked = true }
            return (200, #"{"token":"tok","unlocked":\#(unlocked),"tier":"\#(unlocked ? "Beta" : "")","kind":\#(body?["code"] == nil ? "null" : "\"tier\"")}"#)
        }
        await store.refreshBots()
        XCTAssertTrue(store.registered, "Opening the list registers the device without a code")
        XCTAssertEqual(codes, [nil]); XCTAssertEqual(credentials.token, "tok")
        XCTAssertFalse(store.unlocked); XCTAssertEqual(store.list?.bots.map(\.id), ["croquis-coach"])

        let wrong = await store.redeem(code: "wrong")
        XCTAssertFalse(wrong); XCTAssertEqual(store.redeemError, .badCode); XCTAssertFalse(store.unlocked)
        let right = await store.redeem(code: " tegnal ")
        XCTAssertTrue(right); XCTAssertTrue(store.unlocked); XCTAssertNil(store.redeemError)
        XCTAssertEqual(codes, [nil, "wrong", "tegnal"])
        XCTAssertEqual(store.list?.bots.map(\.id), ["croquis-coach", "sketch-buddy"], "The tester bots are listed after the code")

        // The server forgot the token: the device registers again by itself and keeps its list.
        var forgotten = true
        let previous = transport.respond
        transport.respond = { request in
            if request.url?.path == "/v1/bots", forgotten { forgotten = false; return (401, #"{"error":"token"}"#) }
            return try previous(request)
        }
        await store.refreshBots()
        XCTAssertTrue(store.registered); XCTAssertEqual(codes.last, nil as String?); XCTAssertEqual(store.list?.bots.count, 2)
    }

    func testATesterBotWithoutTheCodeAsksForIt() async throws {
        let (store, transport, _, _) = makeStore()
        transport.sse = { _ in (403, [#"{"error":"code"}"#]) }
        let thread = store.newThread(bot: "sketch-buddy")
        store.send("hi", in: thread)
        await waitUntilIdle(store)
        XCTAssertEqual(store.failure(thread), .needsCode)
        XCTAssertFalse(ChatError.needsCode.retryable, "Asking again does not help: the code does")
        XCTAssertFalse(store.unlocked)
    }

    func testTheListIsSavedAndShownOffline() async throws {
        let (store, transport, credentials, disk) = makeStore()
        transport.respond = { _ in (200, #"{"access":"code","tier":"","credits":{"weekly":100,"weeklyLeft":12,"bonus":0},"notice":"","bots":[{"id":"croquis-coach","name":"Coach","capabilities":[]}]}"#) }
        await store.refreshBots()
        XCTAssertEqual(store.list?.bots.map(\.id), ["croquis-coach"]); XCTAssertEqual(store.credits?.left, 12); XCTAssertFalse(store.offline)
        let later = ChatStore(client: store.client, credentials: credentials, disk: disk)
        XCTAssertEqual(later.list?.bots.map(\.id), ["croquis-coach"], "The saved list shows before the server answers")
        XCTAssertEqual(later.credits?.weeklyLeft, 12, "So do the credits")
        transport.respond = { _ in throw URLError(.timedOut) }
        await later.refreshBots()
        XCTAssertTrue(later.offline); XCTAssertEqual(later.listError, .offline); XCTAssertEqual(later.list?.bots.count, 1)
    }

    func testAConversationStreamsIsKeptOnTheDeviceAndCanBeDeleted() async throws {
        let (store, transport, credentials, disk) = makeStore()
        var bodies: [[String: Any]] = []
        transport.sse = { request in
            bodies.append(try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]))
            return (200, [
                "event: text\ndata: {\"delta\":\"그럼 \"}\n\nevent: text\ndata: {\"delta\":\"해 볼까요?\"}\n\n",
                "event: tool\ndata: {\"name\":\"exercise\",\"input\":\(Self.exerciseJSON)}\n\n",
                "event: tool\ndata: {\"name\":\"choices\",\"input\":{\"options\":[\"좋아요\",\"다른 거\"]}}\n\n",
                "event: tool\ndata: {\"name\":\"hologram\",\"input\":{\"x\":1}}\n\n",
                "event: done\ndata: {\"stop\":\"end_turn\",\"cost\":31,\"credits\":{\"weekly\":100,\"weeklyLeft\":41,\"bonus\":5}}\n\n",
            ])
        }
        let thread = store.newThread(bot: "croquis-coach")
        store.send("  명암이 좀 부족해 ", in: thread)
        await waitUntilIdle(store)
        var messages = store.messages(thread)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(messages[0].text, "명암이 좀 부족해")
        XCTAssertEqual(messages[1].text, "그럼 해 볼까요?")
        XCTAssertEqual(messages[1].tools.map(\.name), ["exercise", "choices", "hologram"], "An unknown tool stays in the history")
        XCTAssertEqual(messages[1].cost, 31, "The answer keeps what it cost")
        XCTAssertEqual(store.credits, ChatCredits(weekly: 100, weeklyLeft: 41, bonus: 5)); XCTAssertEqual(store.credits?.left, 46)
        XCTAssertEqual((bodies[0]["messages"] as? [[String: Any]])?.count, 1)
        XCTAssertNil(bodies[0]["model"], "No pick made: the server's default")

        // Finishing the exercise sends nothing yet: the person picks an answer, and it goes with every tool's result in order.
        let answer = messages[1]
        store.finishExercise(.init(completed: true, seconds: 252, goal: 300), kind: .time, tool: answer.tools[0].id, in: answer.id, thread: thread)
        await waitUntilIdle(store)
        XCTAssertEqual(store.messages(thread).count, 2, "Done waits for an answer")
        let finish = try XCTUnwrap(store.finishReplies(thread))
        XCTAssertTrue(finish.completed)
        XCTAssertEqual(finish.replies, ChatExerciseText.replies(completed: true), "A card without its own answers gets the app's")
        XCTAssertEqual(finish.replies.count, 3)
        store.answerFinish(finish.replies[1], thread: thread)
        await waitUntilIdle(store)
        XCTAssertNil(store.finishReplies(thread))
        messages = store.messages(thread)
        XCTAssertEqual(messages.map(\.role), [.user, .assistant, .user, .assistant])
        XCTAssertEqual(messages[2].text, finish.replies[1]); XCTAssertEqual(messages[2].results, ["completed", "shown", "shown"])
        XCTAssertEqual(messages[1].tools[0].result, "completed")
        XCTAssertEqual(messages[1].tools[0].outcome?.seconds, 252, "How it went stays on the card")
        let sent = try XCTUnwrap(bodies.last?["messages"] as? [[String: Any]])
        XCTAssertEqual(sent.last?["results"] as? [String], ["completed", "shown", "shown"])

        // A choice is that tool's result and the next message.
        let second = messages[3]
        let choices = try XCTUnwrap(second.tools.first { $0.name == "choices" })
        store.choose("다른 거", tool: choices.id, in: second.id, thread: thread)
        await waitUntilIdle(store)
        messages = store.messages(thread)
        XCTAssertEqual(messages[4].text, "다른 거"); XCTAssertEqual(messages[4].results, ["shown", "다른 거", "shown"])

        // Kept on the device: another store over the same folder sees it, in the list too.
        let reopened = ChatStore(client: store.client, credentials: credentials, disk: disk)
        // Dates go through seconds since 1970 and may differ in the last bits; everything else is the same.
        func undated(_ list: [ChatMessage]) -> [ChatMessage] { list.map { var m = $0; m.date = .distantPast; return m } }
        XCTAssertEqual(undated(reopened.messages(thread)), undated(messages))
        XCTAssertEqual(zip(reopened.messages(thread), messages).map { abs($0.date.timeIntervalSince($1.date)) < 0.001 }, Array(repeating: true, count: messages.count))
        XCTAssertEqual(reopened.recentThreads.map(\.id), [thread])
        XCTAssertEqual(reopened.recentThreads.first?.preview, "그럼 해 볼까요?"); XCTAssertEqual(reopened.recentThreads.first?.previewMine, false)
        reopened.deleteThread(thread)
        XCTAssertEqual(reopened.messages(thread), [])
        let again = ChatStore(client: store.client, credentials: credentials, disk: disk)
        XCTAssertEqual(again.messages(thread), [], "Deleted on disk too")
        XCTAssertTrue(again.threads.isEmpty)
    }

    func testAFailedAnswerKeepsTheQuestionForRetryAndARefusalIsMarked() async throws {
        let (store, transport, _, _) = makeStore()
        let thread = store.newThread(bot: "croquis-coach")
        transport.sse = { _ in (502, [#"{"error":"upstream"}"#]) }
        store.send("hi", in: thread)
        await waitUntilIdle(store)
        XCTAssertEqual(store.failure(thread), .upstream)
        XCTAssertEqual(store.messages(thread).map(\.role), [.user], "No half answer is kept")
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"Sorry.\"}\n\nevent: tool\ndata: {\"name\":\"choices\",\"input\":{\"options\":[\"a\",\"b\"]}}\n\nevent: done\ndata: {\"stop\":\"refusal\",\"cost\":2}\n\n"]) }
        store.retry(thread)
        await waitUntilIdle(store)
        XCTAssertNil(store.failure(thread))
        XCTAssertEqual(store.messages(thread).last?.refused, true)
        transport.sse = { _ in (429, [#"{"error":"credits"}"#]) }
        store.send("again", in: thread)
        await waitUntilIdle(store)
        XCTAssertEqual(store.failure(thread), .credits)
        XCTAssertFalse(ChatError.credits.retryable)
    }

    func testAnExerciseLeftWithoutFinishingIsSentAsShown() async throws {
        let (store, transport, _, _) = makeStore()
        let thread = store.newThread(bot: "croquis-coach")
        transport.sse = { _ in (200, ["event: tool\ndata: {\"name\":\"exercise\",\"input\":\(Self.exerciseJSON)}\n\nevent: done\ndata: {}\n\n"]) }
        store.send("hands", in: thread)
        await waitUntilIdle(store)
        store.send("I looked but did not draw", in: thread)
        await waitUntilIdle(store)
        XCTAssertEqual(store.messages(thread)[2].results, ["shown"])
    }

    // MARK: Exercise

    func testAnExerciseBecomesARouletteMission() throws {
        let exercise = try XCTUnwrap(ChatExercise(Self.exerciseInput))
        let mission = exercise.mission()
        XCTAssertEqual(mission.kind, .time); XCTAssertEqual(mission.goal, 300)
        XCTAssertEqual(mission.text, "밝은 면, 중간, 그림자만 칠해 보세요.")
        XCTAssertEqual(mission.selections.map(\.text), ["명암 3단계 크로키"])
        XCTAssertEqual(Set(mission.tags), ["solo", "monochrome", "chiaroscuro"])
        XCTAssertEqual(exercise.mission(tags: ["solo"]).tags, ["solo"])

        let count = try XCTUnwrap(ChatExercise(.object(["title": .string("Gesture"), "instruction": .string(""), "tags": .array([]),
                                                         "goal": .object(["kind": .string("count"), "value": .number(10)])])))
        XCTAssertEqual(count.mission().kind, .count); XCTAssertEqual(count.mission().text, "Gesture", "No instruction: the title is the mission")

        func input(_ tags: [String], kind: String = "time", value: Double = 60, title: String = "T") -> ChatJSON {
            .object(["title": .string(title), "instruction": .string("i"), "tags": .array(tags.map(ChatJSON.string)),
                     "goal": .object(["kind": .string(kind), "value": .number(value)])])
        }
        XCTAssertNil(ChatExercise(input(["a", "b", "c", "d", "e", "f"])), "At most five tags")
        XCTAssertNil(ChatExercise(input(["rating:explicit"])), "Tags never carry filters")
        XCTAssertNil(ChatExercise(input(["-solo"])))
        XCTAssertNil(ChatExercise(input([], value: 5)), "time is 10–3600 seconds")
        XCTAssertNil(ChatExercise(input([], kind: "count", value: 101)), "count is 1–100")
        XCTAssertNil(ChatExercise(input([], kind: "laps")))
        XCTAssertNil(ChatExercise(input([], title: " ")))
        XCTAssertNil(ChatImages(.object(["tags": .array([]), "caption": .string("x")])), "images needs 1–3 tags")
        XCTAssertNil(ChatChoices(.object(["options": .array([.string("only one")])])))
        XCTAssertNotNil(ChatChoices(.object(["options": .array([.string("a"), .string("b")])])))
    }

    // MARK: §11 video mode and free tags

    func testTagsAreFreeButAtomicAndVideoExercisesNeedAQuery() throws {
        func input(_ extra: [String: ChatJSON], tags: [String] = []) -> ChatJSON {
            var object: [String: ChatJSON] = ["title": .string("T"), "instruction": .string("i"), "tags": .array(tags.map(ChatJSON.string)),
                                              "goal": .object(["kind": .string("time"), "value": .number(60)])]
            object.merge(extra) { $1 }
            return .object(object)
        }
        XCTAssertNotNil(ChatExercise(input([:], tags: ["some_artist", "not_in_any_list"])), "§11.3: any atomic tag, in the bot's list or not")
        XCTAssertNil(ChatExercise(input([:], tags: ["long hair"])), "Still one word")
        XCTAssertNotNil(ChatImages(.object(["tags": .array([.string("artist_name")]), "caption": .string("")])))
        // §11.2 revised: references are what the exercise carries — tags and/or a query.
        let video = try XCTUnwrap(ChatExercise(input(["query": .string(" figure drawing ")])))
        XCTAssertTrue(video.hasVideos); XCTAssertFalse(video.hasImages); XCTAssertEqual(video.videoQuery, "figure drawing")
        let both = try XCTUnwrap(ChatExercise(input(["query": .string("figure drawing")], tags: ["solo"])))
        XCTAssertTrue(both.hasVideos && both.hasImages, "Both kinds of references")
        let neither = try XCTUnwrap(ChatExercise(input(["query": .string("")])))
        XCTAssertFalse(neither.hasVideos); XCTAssertTrue(neither.hasImages, "Neither: the image feed, as before §11")
        XCTAssertNil(ChatExercise(input(["query": .string(String(repeating: "가", count: 81))])))
        XCTAssertNotNil(ChatExercise(input(["query": .string(String(repeating: "가", count: 80))])))
        // The first §11 builds stored `media`; those still read.
        let legacy = try XCTUnwrap(ChatExercise(input(["media": .string("video"), "query": .string("figure drawing")])))
        XCTAssertTrue(legacy.hasVideos); XCTAssertFalse(legacy.hasImages)
        XCTAssertNil(ChatExercise(input(["media": .string("video")])), "An old video exercise needs its query")
        XCTAssertNil(ChatExercise(input(["media": .string("video"), "query": .string("  ")])))
        XCTAssertNil(ChatExercise(input(["media": .string("audio"), "query": .string("q")])), "Only image or video")
        XCTAssertFalse(try XCTUnwrap(ChatExercise(input(["media": .string("image"), "query": .string("")]))).hasVideos)
        XCTAssertFalse(try XCTUnwrap(ChatExercise(Self.exerciseInput)).hasVideos, "No query: images only, as before")
        XCTAssertEqual(ChatVideos(.object(["query": .string("croquis"), "caption": .string("c")])), ChatVideos(query: "croquis", caption: "c"))
        XCTAssertNil(ChatVideos(.object(["query": .string(""), "caption": .string("c")])))
        XCTAssertNil(ChatVideos(.object(["caption": .string("c")])))
        XCTAssertTrue(ChatCapability.known.contains("videos"), "A bot with videos does not ask for an update")
    }

    func testVideosAreOfferedOnlyWhileVideoModeIsUsable() async throws {
        XCTAssertEqual(ChatSupports.current(safeMode: false, videoSites: 1), ["videos", "censor", "replies"])
        XCTAssertEqual(ChatSupports.current(safeMode: true, videoSites: 2), ["censor", "replies"], "Safe Mode (or censor) hides video mode")
        XCTAssertEqual(ChatSupports.current(safeMode: false, videoSites: 0), ["censor", "replies"], "No video website connected")
        let history: [ChatMessage] = [.init(role: .user, text: "hi")]
        func body(_ request: ChatWireRequest?) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(XCTUnwrap(request))) as? [String: Any])
        }
        XCTAssertEqual(try body(ChatWireRequest.make(bot: "croquis-coach", locale: "ko", supports: ["videos"], history: history))["supports"] as? [String], ["videos"])
        XCTAssertNil(try body(ChatWireRequest.make(bot: "croquis-coach", locale: "ko", history: history))["supports"], "Nothing to say: left out, as older apps send it")

        let (store, transport, _, _) = makeStore()
        var sent: [Any?] = []
        transport.sse = { request in
            let object = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            sent.append(object?["supports"])
            return (200, ["event: done\ndata: {}\n\n"])
        }
        var usable = true
        store.supports = { ChatSupports.current(safeMode: !usable, videoSites: 1) }
        let thread = store.newThread(bot: "croquis-coach")
        store.send("a", in: thread); await waitUntilIdle(store)
        usable = false
        store.send("b", in: thread); await waitUntilIdle(store)
        XCTAssertEqual(sent.first as? [String], ["videos", "censor", "replies"])
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.last as? [String], ["censor", "replies"], "Read at each send: Safe Mode turned on in between")
    }

    func testAVideoExerciseFindsVideoModesVideosOrSaysItCannot() async throws {
        let input: ChatJSON = .object(["title": .string("영상 크로키"), "instruction": .string(""), "tags": .array([]),
                                       "goal": .object(["kind": .string("time"), "value": .number(120)]),
                                       "media": .string("video"), "query": .string("figure drawing")])
        let exercise = try XCTUnwrap(ChatExercise(input))
        let (store, _, _, _) = makeStore()
        let booru = try BooruStore()
        let source = BooruClient(session: URLSession(configuration: .ephemeral))
        let run = try ChatExerciseRun(exercise: exercise, threadID: UUID(), messageID: UUID(), toolID: UUID())
        run.prepare(chat: store, booru: booru, source: source, videos: VideoFixtureSource())
        for _ in 0..<100 where run.searchingVideos { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(run.searchingVideos)
        XCTAssertNil(run.place, "No tags: no image search for an exercise with a query")
        XCTAssertEqual(run.videos.count, ChatVideoSupport.limit, "The first page of video mode's search, at most twelve")
        XCTAssertNil(run.videoFailure); XCTAssertFalse(run.videoUnavailable)
        XCTAssertEqual(run.controller.session.phase, .active, "The roulette's clock runs a video exercise too")

        let empty = try ChatExerciseRun(exercise: ChatExercise(title: "e", instruction: "", tags: [], goal: .init(kind: "count", value: 3), media: "video", query: "empty"),
                                        threadID: UUID(), messageID: UUID(), toolID: UUID())
        empty.prepare(chat: store, booru: booru, source: source, videos: VideoFixtureSource())
        for _ in 0..<100 where empty.searchingVideos { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(empty.videos, []); XCTAssertNil(empty.videoFailure)

        // Both kinds: the image search and the video search each run.
        let both = try ChatExerciseRun(exercise: ChatExercise(title: "b", instruction: "", tags: ["solo"], goal: .init(kind: "count", value: 3), query: "figure drawing"),
                                       threadID: UUID(), messageID: UUID(), toolID: UUID())
        both.prepare(chat: store, booru: booru, source: source, videos: VideoFixtureSource())
        XCTAssertNotNil(both.place, "Tags: the image search runs too")
        for _ in 0..<100 where both.searchingVideos { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(both.videos.count, ChatVideoSupport.limit)

        let off = try ChatExerciseRun(exercise: exercise, threadID: UUID(), messageID: UUID(), toolID: UUID())
        off.prepare(chat: store, booru: booru, source: source, videos: nil)
        XCTAssertTrue(off.videoUnavailable, "Video mode cannot be used now: a quiet state, never a search")
        XCTAssertFalse(off.searchingVideos)
    }

    func testEmptySearchesDropTagsFromTheEnd() async {
        XCTAssertEqual(ChatTags.attempts(["solo", "monochrome", "chiaroscuro"]), [["solo", "monochrome", "chiaroscuro"], ["solo", "monochrome"], ["solo"], []])
        XCTAssertEqual(ChatTags.attempts([]), [[]])
        var tried: [[String]] = []
        let found = await ChatTags.firstWithResults(["a", "b", "c"]) { tags in tried.append(tags); return tags == ["a"] }
        XCTAssertEqual(found, ["a"]); XCTAssertEqual(tried, [["a", "b", "c"], ["a", "b"], ["a"]])
        let failing = await ChatTags.firstWithResults(["a", "b", "c"]) { tags in tags.count >= 3 ? nil : tags.count == 2 }
        XCTAssertEqual(failing, ["a", "b"], "A failed search (a guest's tag limit) is passed over like an empty one")
        let nothing = await ChatTags.firstWithResults(["a", "b"]) { _ in false }
        XCTAssertEqual(nothing, ["a", "b"], "Nothing anywhere: the feed shows its own empty state")
    }

    func testAPresetMissionUsesTheRouletteControlsWithoutReelsOrEnding() throws {
        var now = Date(timeIntervalSince1970: 1_000)
        let mission = try XCTUnwrap(ChatExercise(Self.exerciseInput)).mission()
        let controller = try ChallengeSessionController(preset: mission, title: "명암 3단계 크로키", now: { now })
        XCTAssertEqual(controller.session.phase, .active)
        XCTAssertEqual(controller.session.mission, mission)
        XCTAssertEqual(controller.session.remaining, 300)
        XCTAssertTrue(controller.session.canSearchImages)
        controller.toggleTimer()
        now += 301
        controller.tick()
        XCTAssertEqual(controller.session.phase, .ready)
        controller.complete()
        XCTAssertEqual(controller.session.phase, .idle, "No ending: the score target is never reached")
        XCTAssertGreaterThan(controller.session.score, 0)

        let counting = try ChallengeSessionController(preset: ChallengeMission(selections: [.init(text: "x")], kind: .count, goal: 2, text: "x"), title: "x")
        counting.skip()
        XCTAssertEqual(counting.session.phase, .idle); XCTAssertEqual(counting.session.score, 0, "Skipping scores nothing")
        XCTAssertNoThrow(try ChallengeSessionController(preset: mission, title: String(repeating: "긴", count: 300)), "Long titles still make a valid game")
    }

    // MARK: Running exercise

    func testARunningExerciseUsesTheRouletteEngineAndTellsTheCoach() async throws {
        let (store, transport, _, _) = makeStore()
        let thread = store.newThread(bot: "croquis-coach")
        transport.sse = { _ in (200, ["event: tool\ndata: {\"name\":\"exercise\",\"input\":\(Self.exerciseJSON)}\n\nevent: done\ndata: {}\n\n"]) }
        store.send("shading", in: thread)
        await waitUntilIdle(store)
        let answer = store.messages(thread)[1]
        let exercise = try XCTUnwrap(ChatExercise(answer.tools[0].input))
        let run = try ChatExerciseRun(exercise: exercise, threadID: thread, messageID: answer.id, toolID: answer.tools[0].id)
        store.begin(run)
        XCTAssertFalse(run.paused, "Start starts the clock")
        run.togglePause(); XCTAssertTrue(run.paused)
        run.togglePause(); XCTAssertFalse(run.paused)
        // The user talks to the coach mid-exercise: the tool is answered as shown.
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"Keep going\"}\n\nevent: done\ndata: {}\n\n"]) }
        store.send("is this right?", in: thread)
        await waitUntilIdle(store)
        XCTAssertEqual(store.messages(thread)[2].results, ["shown"])
        XCTAssertTrue(store.run === run, "The exercise keeps running while the user talks")
        // Done later: the coach hears it as a note in front of the answer picked, since the tool was already answered.
        store.finishRun(completed: true)
        await waitUntilIdle(store)
        XCTAssertNil(store.run)
        XCTAssertEqual(store.messages(thread).count, 4, "Done waits for an answer")
        let finish = try XCTUnwrap(store.finishReplies(thread))
        store.answerFinish(finish.replies[0], thread: thread)
        await waitUntilIdle(store)
        let messages = store.messages(thread)
        XCTAssertNil(messages[4].note)
        XCTAssertTrue(messages[4].text.hasSuffix("\n" + finish.replies[0]), messages[4].text)
        XCTAssertNil(store.finishReplies(thread))
        XCTAssertEqual(messages[1].tools[0].result, "completed")
        XCTAssertEqual(messages[1].tools[0].outcome?.completed, true)
        XCTAssertEqual(run.controller.session.phase, .idle, "Ended through the engine, which closes a viewer opened from it")
    }

    func testExerciseWordingIsTheChatsOwn() {
        XCTAssertEqual(ChatExerciseText.clock(305), "5:05")
        XCTAssertEqual(ChatExerciseText.clock(3725), "1:02:05")
        XCTAssertEqual(ChatExerciseText.clock(-3), "0:00")
        // The words come from the strings files; only their shape is checked here.
        XCTAssertNotEqual(ChatExerciseText.duration(300), ChatExerciseText.duration(90))
        XCTAssertTrue(ChatExerciseText.duration(90).contains("1") && ChatExerciseText.duration(90).contains("30"))
        XCTAssertTrue(ChatExerciseText.duration(30).contains("30"))
        XCTAssertFalse(ChatExerciseText.duration(300).contains("0 "), "Whole minutes have no seconds part")
        XCTAssertTrue(ChatExerciseText.summary(.init(completed: true, count: 2, goal: 5)).contains("2"))
        XCTAssertNotEqual(ChatExerciseText.summary(.init(completed: false, goal: 5)), ChatExerciseText.summary(.init(completed: true, seconds: 60, goal: 300)))
    }

    // MARK: Characters (§7)

    func testCharacterFieldsDecodeLeniently() throws {
        let json = """
            {"id": "cafe-haru", "name": "Haru", "safe": true, "userName": "  ", "hashtags": ["a", "", "b"],
             "description": {"ko": "**소개**"},
             "images": [{"name": "smile", "url": "https://example.com/a.png"}, {"name": "bad"}, {"name": "plain", "url": "http://example.com/b.png"}],
             "starts": [{"id": "rain", "title": "Rain", "situation": "{{user}} walks in", "message": "Hi {{user}}", "suggestions": ["a", "b", "c", "d"]}, {"title": "no id"}]}
            """
        let bot = try JSONDecoder().decode(ChatBot.self, from: Data(json.utf8))
        XCTAssertNil(bot.userName, "A blank default name is no name")
        XCTAssertEqual(bot.hashtags, ["a", "b"])
        XCTAssertEqual(bot.images.map(\.name), ["smile", "plain"])
        XCTAssertNotNil(bot.image(named: "smile")?.link); XCTAssertNil(bot.image(named: "plain")?.link, "Only https pictures load")
        XCTAssertEqual(bot.starts.map(\.id), ["rain"])
        XCTAssertEqual(bot.starts[0].suggestions.count, 3)
        XCTAssertEqual(bot.starts[0].guide, "")
        XCTAssertEqual(bot.start("unknown")?.id, "rain", "An unknown start is the first, as the server picks")
        XCTAssertEqual(bot.description?.resolved("ko"), "**소개**")
    }

    func testUserNameFillsOnlyWhenThereIsOne() {
        XCTAssertEqual(ChatUserName.apply("Hi {{user}}, {{user}}!", name: "Mina"), "Hi Mina, Mina!")
        XCTAssertEqual(ChatUserName.apply("Hi {{user}}", name: nil), "Hi {{user}}")
        XCTAssertEqual(ChatUserName.apply("Hi {{user}}", name: "  "), "Hi {{user}}")
    }

    func testAStartOpensTheHistoryAndTravelsWithStartAndUser() async throws {
        let (store, transport, _, disk) = makeStore()
        transport.respond = { _ in (200, Self.characterList) }
        await store.refreshBots()
        let bot = try XCTUnwrap(store.bot("cafe-haru"))
        let thread = store.threadToOpen(bot: "cafe-haru")
        XCTAssertEqual(store.start(of: bot, in: thread)?.id, "rain", "The first start until one is chosen")
        store.setStart("night", botID: "cafe-haru")
        XCTAssertEqual(store.start(of: bot, in: thread)?.id, "night")
        XCTAssertEqual(store.userName(for: bot), "Guest", "The bot's default name")
        store.setUserName(" Mina ", botID: "cafe-haru")
        XCTAssertEqual(store.userName(for: bot), "Mina")
        XCTAssertEqual(store.display("Hi {{user}}", bot: bot), "Hi Mina")
        var body: [String: Any] = [:]
        transport.sse = { request in
            body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            return (200, ["event: text\ndata: {\"delta\":\"*smiles*\"}\n\nevent: done\ndata: {}\n\n"])
        }
        store.send("hello", in: thread)
        await waitUntilIdle(store)
        let messages = store.messages(thread)
        XCTAssertEqual(messages.map(\.role), [.assistant, .user, .assistant])
        XCTAssertEqual(messages[0].start, "night"); XCTAssertEqual(messages[0].text, "Late again, {{user}}?", "Kept as the settings wrote it")
        XCTAssertEqual(body["start"] as? String, "night")
        XCTAssertEqual(body["user"] as? String, "Mina")
        let sent = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(sent.first?["role"] as? String, "assistant")
        XCTAssertEqual(sent.first?["text"] as? String, "Late again, Mina?", "The opening message goes first, with the name filled in")
        // Choosing another start now changes nothing in this conversation, only the next one.
        store.setStart("rain", botID: "cafe-haru")
        XCTAssertEqual(store.start(of: bot, in: thread)?.id, "night")
        let next = store.newThread(bot: "cafe-haru", start: "rain")
        XCTAssertNotEqual(next, thread)
        XCTAssertEqual(store.start(of: bot, in: next)?.id, "rain")
        XCTAssertEqual(store.threadToOpen(bot: "cafe-haru"), thread, "A card opens the latest conversation with something in it")
        XCTAssertEqual(disk.state().userNames?["cafe-haru"], "Mina", "Kept per bot on the device")
    }

    func testTheOpeningMessageGoesOnlyWhileNothingAfterItWasDropped() throws {
        let opening = ChatMessage(role: .assistant, text: "Hello {{user}}", start: "a")
        let short = try XCTUnwrap(ChatWireRequest.make(bot: "cafe-haru", locale: "ko", start: "a", user: nil, history: [opening, .init(role: .user, text: "hi")]))
        XCTAssertEqual(short.messages.map(\.role), [.assistant, .user])
        XCTAssertEqual(short.messages[0].text, "Hello {{user}}", "No name: left as written")
        XCTAssertNil(short.user)
        let long = String(repeating: "x", count: 1990)
        var history = [opening]
        for _ in 0..<40 { history += [.init(role: .user, text: long), .init(role: .assistant, text: long)] }
        history.append(.init(role: .user, text: "last"))
        let trimmed = try XCTUnwrap(ChatWireRequest.make(bot: "cafe-haru", locale: "ko", start: "a", user: String(repeating: "n", count: 60), history: history))
        XCTAssertEqual(trimmed.messages.first?.role, .user, "Trimmed: the server has the opening in its prompt")
        XCTAssertEqual(trimmed.user?.count, 40)
    }

    // MARK: Pictures and Markdown (§7.5, §7.7)

    func testImageTagsBecomePicturesAndUnfinishedOnesHide() {
        let known: (String) -> Bool = { ["smile", "라테"].contains($0) }
        XCTAssertEqual(ChatImageTags.pieces(#"Hi <img name="smile"> there"#, known: known), [.text("Hi "), .image("smile"), .text(" there")])
        XCTAssertEqual(ChatImageTags.pieces(#"<IMG  name='라테' />done"#, known: known), [.image("라테"), .text("done")])
        XCTAssertEqual(ChatImageTags.pieces(#"a<img name="unknown">b"#, known: known), [.text("ab")], "Unknown names show nothing")
        XCTAssertEqual(ChatImageTags.pieces("a < b", known: known), [.text("a < b")], "A plain < stays")
        // While streaming, a tag arrives in pieces: nothing of it shows until it closes.
        let full = #"Look <img name="smile"> here"#
        var shown: [[ChatImageTags.Piece]] = []
        for end in full.indices { shown.append(ChatImageTags.pieces(String(full[..<end]), known: known)) }
        for pieces in shown {
            for piece in pieces { if case .text(let text) = piece { XCTAssertFalse(text.contains("<"), "Half a tag never shows: \(text)") } }
        }
        XCTAssertEqual(ChatImageTags.hidingIncomplete("text <im"), "text ")
        XCTAssertEqual(ChatImageTags.hidingIncomplete(#"text <img name="sm"#), "text ")
        XCTAssertEqual(ChatImageTags.hidingIncomplete("2 <"), "2 ")
        XCTAssertEqual(ChatImageTags.hidingIncomplete("<b>bold</b>"), "<b>bold</b>")
        XCTAssertEqual(ChatImageTags.plain(#"a<img name="smile">b"#), "ab")
    }

    func testMarkdownBlocks() {
        let text = """
            # Title
            First line
            second line

            > "Next," she said.
            > Softly.

            - one
            - two
              more of two
            3. three

            ---
            ```status
            HP: 10
            <img name="x">
            ```
            Tail
            """
        XCTAssertEqual(ChatMarkdown.blocks(text), [
            .heading(level: 1, text: "Title"),
            .paragraph("First line\nsecond line"),
            .quote("\"Next,\" she said.\nSoftly."),
            .list(ordered: false, start: 1, items: ["one", "two\nmore of two"]),
            .list(ordered: true, start: 3, items: ["three"]),
            .rule,
            .code(language: "status", text: "HP: 10\n<img name=\"x\">", closed: true),
            .paragraph("Tail"),
        ])
        XCTAssertEqual(ChatMarkdown.blocks("```\nHP: 1\nMP"), [.code(language: "", text: "HP: 1\nMP", closed: false)], "A status window still streaming is already a code block")
        XCTAssertEqual(ChatMarkdown.blocks("#hashtag and *stars*"), [.paragraph("#hashtag and *stars*")], "No space after # is not a heading")
        XCTAssertEqual(ChatMarkdown.blocks("-not a list\n1.5 times"), [.paragraph("-not a list\n1.5 times")])
        XCTAssertEqual(ChatMarkdown.blocks("\n\n"), [])
    }

    static let characterList = """
        {"access":"code","dailyLimit":30,"remaining":30,"bots":[{"id":"cafe-haru","name":"Haru","safe":true,"userName":"Guest",
         "starts":[{"id":"rain","title":"Rain","situation":"{{user}} comes in","message":"Hi {{user}}"},
                   {"id":"night","title":"Night","situation":"Closing time","message":"Late again, {{user}}?","guide":"Talk","suggestions":["Coffee"]}]}]}
        """

    // MARK: Shop

    func testTheShopSellsChatbots() throws {
        let json = """
            {"format": "tegnal-lab-shop", "schemaVersion": 1, "currency": "보석", "sections": [{"title": "챗봇", "items": [
              {"id": "chatbot.pose-mentor", "kind": "chatbot", "bot": "pose-mentor", "name": "포즈 멘토", "price": 0},
              {"id": "chatbot.nobody", "kind": "chatbot", "name": "봇 없음", "price": 10},
              {"id": "chatbot.bad", "kind": "chatbot", "bot": "Bad Id", "name": "틀린 ID", "price": 10}
            ]}]}
            """
        let shop = try LabShop.decode(Data(json.utf8))
        let item = try XCTUnwrap(shop.item("chatbot.pose-mentor"))
        XCTAssertTrue(item.supported); XCTAssertEqual(item.bot, "pose-mentor")
        XCTAssertFalse(shop.item("chatbot.nobody")!.supported)
        XCTAssertFalse(shop.item("chatbot.bad")!.supported)
        let lab = LabStore(course: .bundled, shop: shop, diagnosis: .bundled, records: LabMemoryRecords(), edition: nil)
        let bot = ChatBot(id: "pose-mentor", name: ChatText("Pose"), product: "chatbot.pose-mentor")
        XCTAssertEqual(ChatBotAvailability.of(bot, build: 99, owns: lab.owns), .locked(product: "chatbot.pose-mentor"))
        XCTAssertEqual(lab.buy(item), .bought)
        XCTAssertEqual(ChatBotAvailability.of(bot, build: 99, owns: lab.owns), .available, "Buying it opens the bot")
        XCTAssertFalse(LabShopStyle.kind(item).isEmpty)
    }

    // MARK: Dock, conversations, novel mode, models, credits (§8, §9)

    func testOldOnePerBotFilesBecomeEachBotsFirstConversation() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ChatTests-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let disk = ChatDisk(directory: folder)
        let coach = [ChatMessage(role: .user, text: "손이 어려워요", date: Date(timeIntervalSince1970: 1_000)),
                     ChatMessage(role: .assistant, text: "상자 두 개로 잡아 봐요", stop: "end_turn", date: Date(timeIntervalSince1970: 2_000), cost: 4)]
        let cafe = [ChatMessage(role: .assistant, text: "어서 와", date: Date(timeIntervalSince1970: 3_000), start: "rain"),
                    ChatMessage(role: .user, text: "라테", date: Date(timeIntervalSince1970: 4_000))]
        disk.saveLegacy(coach, botID: "croquis-coach")
        disk.saveLegacy(cafe, botID: "cafe-haru")
        try Data("not json".utf8).write(to: disk.legacyFolder.appending(path: "broken-bot.json"))
        let store = ChatStore(client: ChatClient(transport: StubChatTransport()), credentials: ChatMemoryCredentials(), disk: disk)
        XCTAssertEqual(Set(store.threads.map(\.bot)), ["croquis-coach", "cafe-haru"])
        XCTAssertEqual(store.recentThreads.map(\.bot), ["cafe-haru", "croquis-coach"], "Ordered by their last message")
        let coachThread = try XCTUnwrap(store.threads(of: "croquis-coach").first)
        XCTAssertEqual(coachThread.id, ChatDisk.legacyID("croquis-coach"))
        XCTAssertEqual(store.messages(coachThread.id).map(\.text), coach.map(\.text))
        XCTAssertEqual(store.messages(coachThread.id).last?.cost, 4)
        XCTAssertEqual(coachThread.count, 2); XCTAssertEqual(coachThread.preview, "상자 두 개로 잡아 봐요"); XCTAssertFalse(coachThread.previewMine)
        XCTAssertEqual(coachThread.created, Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(store.messages(ChatDisk.legacyID("cafe-haru")).first?.start, "rain", "The start's opening stays first")
        XCTAssertTrue(disk.legacyConversation("croquis-coach").isEmpty, "The old files are gone once moved")
        XCTAssertTrue(FileManager.default.fileExists(atPath: disk.legacyFolder.appending(path: "broken-bot.json").path), "An unreadable file is left alone")
        XCTAssertEqual(store.threadToOpen(bot: "croquis-coach"), coachThread.id, "The card opens it")

        // A migration cut short (the old file still there after the move): no second copy.
        disk.saveLegacy(coach, botID: "croquis-coach")
        let again = ChatStore(client: store.client, credentials: ChatMemoryCredentials(), disk: disk)
        XCTAssertEqual(again.threads(of: "croquis-coach").count, 1)
        XCTAssertTrue(disk.legacyConversation("croquis-coach").isEmpty)
    }

    func testTheChatListIsNewestFirstAndDeletionsStick() async throws {
        let (store, transport, credentials, disk) = makeStore()
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"ok\"}\n\nevent: done\ndata: {\"stop\":\"end_turn\",\"cost\":3}\n\n"]) }
        let a = store.newThread(bot: "croquis-coach")
        XCTAssertEqual(store.newThread(bot: "croquis-coach"), a, "An empty conversation waiting is reused")
        XCTAssertTrue(store.recentThreads.isEmpty, "Empty conversations are not listed")
        store.send("first", in: a); await waitUntilIdle(store)
        let b = store.newThread(bot: "cafe-haru")
        store.send("second", in: b); await waitUntilIdle(store)
        let c = store.newThread(bot: "croquis-coach")
        XCTAssertNotEqual(c, a)
        store.send("third", in: c); await waitUntilIdle(store)
        XCTAssertEqual(store.recentThreads.map(\.id), [c, b, a])
        XCTAssertEqual(store.threads(of: "croquis-coach").map(\.id), [c, a])
        XCTAssertEqual(store.threadToOpen(bot: "croquis-coach"), c)
        store.send("more", in: a); await waitUntilIdle(store)
        XCTAssertEqual(store.recentThreads.first?.id, a, "Talking again brings it to the top")
        store.deleteThread(b)
        XCTAssertEqual(store.recentThreads.map(\.id), [a, c])
        _ = store.newThread(bot: "star-academy")
        let reopened = ChatStore(client: store.client, credentials: credentials, disk: disk)
        XCTAssertEqual(reopened.recentThreads.map(\.id), [a, c])
        XCTAssertEqual(reopened.threads.count, 2, "An empty conversation left behind is not kept")
        XCTAssertTrue(reopened.messages(b).isEmpty)
        XCTAssertNotEqual(reopened.threadToOpen(bot: "cafe-haru"), b, "A deleted conversation is never reopened")
    }

    static let pickerList = #"""
        {"access":"code","tier":"","credits":{"weekly":100,"weeklyLeft":90,"bonus":0},"bots":[
         {"id":"moon-inn","name":"Moon","safe":true,"view":"novel","continueText":"이어서","models":["claude-haiku-5-5","claude-sonnet-5-5"],"efforts":["low","medium","high"],
          "options":{"models":[{"id":"claude-haiku-5-5","cost":58},{"id":"claude-sonnet-5-5","cost":220}],"efforts":[{"id":"low","cost":150},{"id":"medium","cost":220},{"id":"high","cost":320}],
                     "default":{"model":"claude-sonnet-5-5","effort":"medium","cost":220},
                     "costs":{"claude-haiku-5-5":{"low":40,"medium":58,"high":"lots"},"claude-sonnet-5-5":{"low":150,"high":320}}}},
         {"id":"croquis-coach","name":"Coach","safe":true,"models":["claude-haiku-5-5"],"efforts":["low"]}]}
        """#

    func testCostsAreReadFromTheTableAndMissingPairsAreUnknown() throws {
        let list = try JSONDecoder().decode(ChatBotList.self, from: Data(Self.pickerList.utf8))
        let moon = list.bots[0]
        let options = try XCTUnwrap(moon.options)
        XCTAssertEqual(moon.view, .novel); XCTAssertEqual(moon.continueText, "이어서")
        XCTAssertEqual(options.cost(model: "claude-haiku-5-5", effort: "low"), 40)
        XCTAssertNil(options.cost(model: "claude-haiku-5-5", effort: "high"), "A value that is not a number is unknown")
        XCTAssertEqual(options.cost(model: "claude-sonnet-5-5", effort: "medium"), 220, "Missing from the table: the default pair's own value")
        XCTAssertNil(options.cost(model: "claude-opus-5-5", effort: "low"), "A pair nobody priced stays unknown, never worked out from the lists")
        XCTAssertTrue(moon.offersChoice); XCTAssertEqual(moon.defaultModel, "claude-sonnet-5-5"); XCTAssertEqual(moon.defaultEffort, "medium")
        let coach = list.bots[1]
        XCTAssertFalse(coach.offersChoice, "One model and one effort: nothing to choose")
        XCTAssertNil(coach.options); XCTAssertEqual(coach.view, .chat, "Chat unless the bot says novel")
        let odd = try JSONDecoder().decode(ChatBot.self, from: Data(#"{"id":"odd-bot","name":"Odd","view":"comic","continueText":"  ","models":"x"}"#.utf8))
        XCTAssertEqual(odd.view, .chat); XCTAssertNil(odd.continueText); XCTAssertEqual(odd.models, [])
    }

    func testTheChosenModelAndEffortTravelAndPriceTheMessage() async throws {
        let (store, transport, _, disk) = makeStore()
        transport.respond = { _ in (200, Self.pickerList) }
        await store.refreshBots()
        let bot = try XCTUnwrap(store.bot("moon-inn"))
        XCTAssertEqual(store.choice(for: bot).model, "claude-sonnet-5-5")
        XCTAssertEqual(store.cost(for: bot), 220)
        XCTAssertEqual(store.cheaperChoice(for: bot)?.cost, 40, "The cheapest pick the 90 credits left cover")
        store.setChoice(model: "claude-haiku-5-5", botID: "moon-inn")
        store.setChoice(effort: "low", botID: "moon-inn")
        XCTAssertEqual(store.cost(for: bot), 40)
        XCTAssertNil(store.cheaperChoice(for: bot), "Nothing cheaper than the cheapest")
        var body: [String: Any] = [:]
        transport.sse = { request in
            XCTAssertTrue(request.value(forHTTPHeaderField: "X-Tegnal-Client")?.hasPrefix("ios/") == true)
            body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            return (200, ["event: text\ndata: {\"delta\":\"…\"}\n\nevent: done\ndata: {\"stop\":\"end_turn\",\"cost\":41,\"credits\":{\"weekly\":100,\"weeklyLeft\":49,\"bonus\":0}}\n\n"])
        }
        let thread = store.newThread(bot: "moon-inn")
        store.send("hello", in: thread); await waitUntilIdle(store)
        XCTAssertEqual(body["model"] as? String, "claude-haiku-5-5"); XCTAssertEqual(body["effort"] as? String, "low")
        XCTAssertEqual(store.credits?.left, 49)
        XCTAssertEqual(disk.state().models?["moon-inn"], "claude-haiku-5-5", "Remembered per bot")
        // A pick the bot no longer offers falls back to its default and is not sent.
        store.setChoice(model: "claude-opus-5-5", botID: "moon-inn")
        XCTAssertEqual(store.choice(for: bot).model, "claude-sonnet-5-5")
        store.send("again", in: thread); await waitUntilIdle(store)
        XCTAssertNil(body["model"]); XCTAssertEqual(body["effort"] as? String, "low")
        // The request itself.
        let request = try XCTUnwrap(ChatWireRequest.make(bot: "moon-inn", locale: "ko", model: "m", effort: "high", history: [.init(role: .user, text: "hi")]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "m"); XCTAssertEqual(object["effort"] as? String, "high")
        // View: the bot's default, then the user's own choice per bot.
        XCTAssertEqual(store.view(for: bot), .novel)
        store.setView(.chat, botID: "moon-inn")
        XCTAssertEqual(store.view(for: bot), .chat); XCTAssertEqual(disk.state().views?["moon-inn"], "chat")
    }

    func testModelNamesAreFriendlyAndUnknownIdsShowAsTheyAre() {
        XCTAssertEqual(ChatModelName.name("claude-haiku-5-5"), "Haiku 5.5")
        XCTAssertEqual(ChatModelName.name("claude-sonnet-5-5"), "Sonnet 5.5")
        XCTAssertEqual(ChatModelName.name("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(ChatModelName.name("claude-opus-6"), "Opus 6")
        XCTAssertEqual(ChatModelName.name("gpt-9"), "gpt-9"); XCTAssertNil(ChatModelName.trait("gpt-9"))
        XCTAssertEqual(ChatModelName.name("claude-mystery-5-5"), "claude-mystery-5-5")
        XCTAssertNotNil(ChatModelName.trait("claude-sonnet-5-5"))
        XCTAssertTrue(ChatModelName.full("claude-haiku-5-5").hasPrefix("Haiku 5.5 · "))
        XCTAssertEqual(ChatModelName.effort("turbo"), "turbo")
    }

    /// 2026-12-06 (e): one field for event and tier codes; an event code may give translation pages, credits or both.
    func testAnEventCodeSaysWhatItGave() async throws {
        let transport = StubChatTransport()
        transport.respond = { _ in (200, #"{"token":"dev.t","unlocked":false,"tier":"","kind":"coupon","granted":0,"pages":50,"expiresAt":null}"#) }
        let answer = try await ChatClient(base: URL(string: "https://chat.test")!, transport: transport).redeem(device: "d", code: "EVENT")
        XCTAssertEqual(answer.pages, 50)
        XCTAssertEqual(ChatCodeField.result(answer), L10n.text("chat.code.pages", 50.formatted()))
        var both = answer
        both.granted = 100
        XCTAssertEqual(ChatCodeField.result(both), L10n.text("chat.code.couponAndPages", 100.formatted(), 50.formatted()))
        var credits = answer
        credits.pages = nil; credits.granted = 100
        XCTAssertEqual(ChatCodeField.result(credits), L10n.text("chat.code.coupon", 100.formatted()))
        let pages = try JSONDecoder().decode(CloudTranslationPages.self, from: Data(#"{"weekly":200,"weeklyLeft":250,"extra":50}"#.utf8))
        XCTAssertEqual(pages.extra, 50)
    }

    func testTierAndCreditsReadWithFieldsMissing() throws {
        let partial = try JSONDecoder().decode(ChatCredits.self, from: Data(#"{"weekly": 600, "weeklyLeft": -4, "resetsAt": "soon", "bonusExpiresAt": null}"#.utf8))
        XCTAssertEqual(partial, ChatCredits(weekly: 600, weeklyLeft: 0, bonus: 0), "Negative counts read as 0, an unreadable time as unknown")
        let older = try JSONDecoder().decode(ChatCredits.self, from: Data(#"{"daily": 100, "dailyLeft": 95, "bonus": 7}"#.utf8))
        XCTAssertEqual(older, ChatCredits(weekly: 100, weeklyLeft: 95, bonus: 7), "The daily shape of an older server")
        let both = try JSONDecoder().decode(ChatCredits.self, from: Data(#"{"weekly": 5000, "weeklyLeft": 1, "daily": 100, "dailyLeft": 99}"#.utf8))
        XCTAssertEqual(both.weekly, 5000, "Weekly wins when both are there")
        let saved = ChatCredits(weekly: 5, weeklyLeft: 4, bonus: 3, resetsAt: Date(timeIntervalSince1970: 1_796_569_200))
        XCTAssertEqual(try JSONDecoder().decode(ChatCredits.self, from: JSONEncoder().encode(saved)), saved, "Saved with the list and read back")
        let list = try JSONDecoder().decode(ChatBotList.self, from: Data(#"{"access":"open","tier":null,"credits":"lots","bots":[]}"#.utf8))
        XCTAssertEqual(list.tier, ""); XCTAssertNil(list.credits)
    }

    func testNovelModeColoursDialogueAcrossQuoteStyles() {
        func dialogue(_ text: String) -> [String] { ChatNovel.segments(text).filter(\.dialogue).map(\.text) }
        XCTAssertEqual(dialogue(#"그가 말했다. "안녕." 그리고 떠났다."#), [#""안녕.""#], "Straight quotes, marks included")
        XCTAssertEqual(dialogue("“어서 와요.” 그녀가 웃었다."), ["“어서 와요.”"])
        XCTAssertEqual(dialogue("「잠깐」 그리고 『책』"), ["「잠깐」", "『책』"])
        XCTAssertEqual(dialogue("“그가 「안녕」이라고 했어.” 끝"), ["“그가 「안녕」이라고 했어.”"], "A quote inside a quote stays dialogue throughout")
        XCTAssertEqual(dialogue(#"“He said "go" twice.” Then"#), [#"“He said "go" twice.”"#], "Straight quotes nest in curly ones")
        XCTAssertEqual(dialogue("문을 닫았다.” 끝"), [], "A closing mark with nothing open is narration")
        XCTAssertEqual(dialogue("“열린 채로\n\n다음 문단"), ["“열린 채로\n"], "A blank line ends a quote left open")
        XCTAssertEqual(dialogue("“한 줄\n둘째 줄” 끝"), ["“한 줄\n둘째 줄”"], "A single line break does not")
        // Streaming: every prefix colours exactly as the whole text does, so nothing shown ever changes colour.
        let full = "그녀가 속삭였다. “「비밀」이야. \"정말\"로.” 그리고 『끝』.\n\n“새 문단"
        let whole = ChatNovel.flags(full)
        for end in 0...full.count {
            XCTAssertEqual(ChatNovel.flags(String(full.prefix(end))), Array(whole.prefix(end)), "Prefix \(end)")
        }
        XCTAssertTrue(ChatNovel.flags("“아직 닫히지").allSatisfy { $0 }, "An open quote is dialogue to the end while it streams")
        // Applied to Markdown as drawn: the marks are gone, the colours follow the drawn text.
        let attributed = ChatRichText.novelAttributed(#"**그가** "안녕" 했다"#)
        XCTAssertEqual(String(attributed.characters), #"그가 "안녕" 했다"#)
        let colours = attributed.runs.map { String(attributed[$0.range].characters) }
        XCTAssertTrue(colours.contains(#""안녕""#))
    }

    func testACutAnswerOffersToContinueClosesItsFenceAndSurvivesReopening() async throws {
        let (store, transport, credentials, disk) = makeStore()
        transport.respond = { _ in (200, Self.pickerList) }
        await store.refreshBots()
        var sent: [String] = []
        transport.sse = { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            sent.append(((body["messages"] as? [[String: Any]])?.last?["text"] as? String) ?? "")
            let stop = sent.count == 1 ? "max_tokens" : "end_turn"
            return (200, ["event: text\ndata: {\"delta\":\"```\\n[상태]\\nHP: 3\"}\n\nevent: done\ndata: {\"stop\":\"\(stop)\",\"cost\":300}\n\n"])
        }
        let thread = store.newThread(bot: "moon-inn")
        XCTAssertNil(store.continuation(thread))
        store.send("들어간다", in: thread); await waitUntilIdle(store)
        XCTAssertEqual(store.messages(thread).last?.cut, true)
        XCTAssertEqual(store.continuation(thread), "이어서")
        let reopened = ChatStore(client: store.client, credentials: credentials, disk: disk)
        XCTAssertEqual(reopened.continuation(thread), "이어서", "The cut state is kept with the answer")
        XCTAssertEqual(ChatMarkdown.closingOpenFence("```\n[상태]\nHP: 3"), "```\n[상태]\nHP: 3\n```")
        XCTAssertEqual(ChatMarkdown.closingOpenFence("a\n~~~~\nb\n~~~~\n"), "a\n~~~~\nb\n~~~~\n", "A closed block is left alone")
        XCTAssertEqual(ChatMarkdown.closingOpenFence("plain"), "plain")
        // The continuation picks up inside the block the cut answer left open.
        XCTAssertEqual(ChatMarkdown.blocks(ChatMarkdown.continuing("호감도 +1\n```\n\n\"따뜻하네.\"", after: "글\n```\n[상태]")),
                       [.code(language: "", text: "호감도 +1", closed: true), .paragraph("\"따뜻하네.\"")])
        XCTAssertEqual(ChatMarkdown.continuing("next", after: "no block"), "next")
        XCTAssertEqual(ChatMarkdown.continuing("next", after: nil), "next")
        store.continueAnswer(thread); await waitUntilIdle(store)
        XCTAssertEqual(sent, ["들어간다", "이어서"])
        XCTAssertNil(store.continuation(thread), "Only the latest answer offers it")
        XCTAssertFalse(store.messages(thread)[1].cut && store.messages(thread).last?.id == store.messages(thread)[1].id)
        // A bot without continueText: the note only.
        let coach = store.newThread(bot: "croquis-coach")
        store.send("x", in: coach); await waitUntilIdle(store)
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"long\"}\n\nevent: done\ndata: {\"stop\":\"max_tokens\"}\n\n"]) }
        store.send("y", in: coach); await waitUntilIdle(store)
        XCTAssertEqual(store.continuation(coach), "")
        store.continueAnswer(coach)
        XCTAssertEqual(store.messages(coach).count, 4, "Nothing is sent without text to send")
    }

    func testRegenerateReplacesTheLastAnswerOnlyWhenNothingIsLost() async throws {
        let (store, transport, _, _) = makeStore()
        var asked: [[String]] = []
        var answers = 0
        transport.sse = { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            asked.append(((body["messages"] as? [[String: Any]]) ?? []).map { $0["text"] as? String ?? "" })
            answers += 1
            return (200, ["event: text\ndata: {\"delta\":\"answer \(answers)\"}\n\nevent: tool\ndata: {\"name\":\"exercise\",\"input\":\(Self.exerciseJSON)}\n\nevent: done\ndata: {}\n\n"])
        }
        let thread = store.newThread(bot: "croquis-coach")
        XCTAssertFalse(store.canRegenerate(thread), "No answer yet")
        store.send("shading", in: thread); await waitUntilIdle(store)
        XCTAssertTrue(store.canRegenerate(thread))
        store.regenerate(thread); await waitUntilIdle(store)
        XCTAssertEqual(store.messages(thread).map(\.text), ["shading", "answer 2"], "The old answer is gone, the question is the same")
        XCTAssertEqual(asked.last, ["shading"])
        // A finished exercise on the answer: regenerating would lose it.
        let answer = store.messages(thread)[1]
        store.finishExercise(.init(completed: true, seconds: 10, goal: 300), kind: .time, tool: answer.tools[0].id, in: answer.id, thread: thread)
        store.answerFinish(try XCTUnwrap(store.finishReplies(thread)?.replies.first), thread: thread)
        await waitUntilIdle(store)
        XCTAssertFalse(store.canRegenerate(thread), "The last turn carried a finished exercise")
        store.regenerate(thread)
        XCTAssertEqual(store.messages(thread).count, 4)
        // The user talks again: offered again.
        store.send("next", in: thread); await waitUntilIdle(store)
        XCTAssertTrue(store.canRegenerate(thread))
        // A failed question has no answer to replace.
        transport.sse = { _ in (502, [#"{"error":"upstream"}"#]) }
        store.send("fails", in: thread); await waitUntilIdle(store)
        XCTAssertFalse(store.canRegenerate(thread))
    }

    // MARK: Compaction (§12)

    func testTheDoneEventCarriesTheCompactionHint() {
        XCTAssertEqual(ChatEvent(.init(event: "done", data: #"{"stop":"end_turn","cost":3,"compact":{"keep":12}}"#)), .done(stop: "end_turn", cost: 3, credits: nil, compact: 12))
        XCTAssertEqual(ChatEvent(.init(event: "done", data: #"{"stop":"end_turn","compact":{"keep":"x"}}"#)), .done(stop: "end_turn", cost: nil, credits: nil), "A malformed hint is no hint")
        XCTAssertEqual(ChatEvent(.init(event: "done", data: #"{"compact":{"keep":0}}"#)), .done(stop: nil, cost: nil, credits: nil))
    }

    func testTheCompactionPlanKeepsTheNewestHalfStartingOnTheUsersText() {
        func m(_ role: ChatMessage.Role, _ text: String) -> ChatMessage { .init(role: role, text: text) }
        let messages = [m(.assistant, "opening"), m(.user, "u1"), m(.assistant, "a1"), m(.user, "u2"), m(.assistant, "a2"), m(.user, "u3"), m(.assistant, "a3")]
        let plan = ChatStore.compactionPlan(messages, after: nil, keep: 3)
        XCTAssertEqual(plan?.folded.map(\.text), ["opening", "u1", "a1"], "Keeping 3 would start on a2: the cut moves back to u2, keeping more")
        XCTAssertEqual(plan?.through, messages[2].id)
        // After a summary only the newer part is considered.
        let next = ChatStore.compactionPlan(messages, after: messages[2].id, keep: 2)
        XCTAssertEqual(next?.folded.map(\.text), ["u2", "a2"])
        XCTAssertNil(ChatStore.compactionPlan(messages, after: messages[4].id, keep: 2), "Nothing older than the newest two")
        XCTAssertNil(ChatStore.compactionPlan(messages, after: nil, keep: 7))
        // A note or an empty results-only message does not open a turn.
        let quiet = [m(.user, "u1"), m(.assistant, "a1"), .init(role: .user, text: "", results: ["completed"]), m(.assistant, "a2"), m(.user, "u3")]
        XCTAssertEqual(ChatStore.compactionPlan(quiet, after: nil, keep: 3)?.folded.map(\.text), ["u1", "a1", "", "a2"], "No user text to start on before u3: the cut moves forward")
    }

    func testAnAnswerOverTheWindowCompactsOnceAndLaterRequestsCarryTheSummary() async throws {
        let (store, transport, _, disk) = makeStore()
        var bodies: [[String: Any]] = []
        var compactions: [[String: Any]] = []
        transport.sse = { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            bodies.append(body)
            let count = (body["messages"] as? [Any])?.count ?? 0
            let hint = count > 4 ? #","compact":{"keep":2}"# : ""
            return (200, ["event: text\ndata: {\"delta\":\"a\(bodies.count)\"}\n\nevent: done\ndata: {\"stop\":\"end_turn\",\"cost\":3\(hint)}\n\n"])
        }
        transport.respond = { request in
            XCTAssertEqual(request.url?.path, "/v1/compact")
            compactions.append(try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]))
            return (200, #"{"summary":{"text":"summary \#(compactions.count)"},"cost":2,"credits":{"weekly":100,"weeklyLeft":50,"bonus":0}}"#)
        }
        let thread = store.newThread(bot: "croquis-coach")
        for word in ["u1", "u2", "u3"] { store.send(word, in: thread); await waitUntilIdle(store); await waitForCompaction(store) }
        XCTAssertEqual(compactions.count, 1, "The third request (5 messages) was over the window: compacted once")
        let folded = try XCTUnwrap(compactions.first)
        XCTAssertEqual((folded["messages"] as? [[String: Any]])?.map { $0["text"] as? String }, ["u1", "a1", "u2", "a2"])
        XCTAssertNil(folded["summary"])
        XCTAssertEqual(folded["bot"] as? String, "croquis-coach")
        let summary = try XCTUnwrap(store.summary(of: thread))
        XCTAssertEqual(summary.text, "summary 1")
        XCTAssertEqual(summary.through, store.messages(thread)[3].id)
        XCTAssertEqual(store.credits?.weeklyLeft, 50, "The balance follows; nothing is said in the conversation")
        XCTAssertEqual(store.messages(thread).map(\.text), ["u1", "a1", "u2", "a2", "u3", "a3"], "The transcript is unchanged")
        // The next request carries the summary and only what came after it.
        store.send("u4", in: thread); await waitUntilIdle(store); await waitForCompaction(store)
        XCTAssertEqual((bodies.last?["summary"] as? [String: Any])?["text"] as? String, "summary 1")
        XCTAssertEqual((bodies.last?["messages"] as? [[String: Any]])?.map { $0["text"] as? String }, ["u3", "a3", "u4"])
        XCTAssertEqual(compactions.count, 1, "3 messages after the summary: under the window, no hint")
        // Kept on disk with the thread; an older index without the field still reads.
        XCTAssertEqual(disk.threads().first { $0.id == thread }?.summary?.text, "summary 1")
        let old = #"[{"id":"\#(UUID().uuidString)","bot":"croquis-coach","created":0,"updated":0,"count":2,"preview":"x","previewMine":false}]"#
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .secondsSince1970
        XCTAssertNil(try decoder.decode([ChatThread].self, from: Data(old.utf8)).first?.summary)
    }

    func testASecondCompactionFoldsTheEarlierSummaryIn() async throws {
        let (store, transport, _, _) = makeStore()
        var compactions: [[String: Any]] = []
        transport.sse = { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            let count = (body["messages"] as? [Any])?.count ?? 0
            return (200, ["event: text\ndata: {\"delta\":\"ok\"}\n\nevent: done\ndata: {\"stop\":\"end_turn\"\(count > 4 ? #","compact":{"keep":2}"# : "")}\n\n"])
        }
        transport.respond = { request in
            compactions.append(try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]))
            return (200, #"{"summary":{"text":"s\#(compactions.count)"}}"#)
        }
        let thread = store.newThread(bot: "croquis-coach")
        for i in 1...5 { store.send("u\(i)", in: thread); await waitUntilIdle(store); await waitForCompaction(store) }
        XCTAssertEqual(compactions.count, 2)
        XCTAssertEqual((compactions[1]["summary"] as? [String: Any])?["text"] as? String, "s1", "The earlier summary goes with the newer messages")
        XCTAssertEqual((compactions[1]["messages"] as? [[String: Any]])?.map { $0["text"] as? String }, ["u3", "ok", "u4", "ok"])
        XCTAssertEqual(store.summary(of: thread)?.text, "s2")
    }

    func testAFailedCompactionIsQuietAndTriedAgainAtTheNextHint() async throws {
        let (store, transport, _, _) = makeStore()
        var calls = 0
        transport.sse = { _ in (200, ["event: done\ndata: {\"stop\":\"end_turn\",\"compact\":{\"keep\":1}}\n\n"]) }
        transport.respond = { _ in calls += 1; return (429, #"{"error":"credits"}"#) }
        let thread = store.newThread(bot: "croquis-coach")
        store.send("u1", in: thread); await waitUntilIdle(store); await waitForCompaction(store)
        XCTAssertEqual(calls, 0, "One message: nothing to fold yet")
        store.send("u2", in: thread); await waitUntilIdle(store); await waitForCompaction(store)
        XCTAssertEqual(calls, 1)
        XCTAssertNil(store.summary(of: thread))
        XCTAssertNil(store.failure(thread), "Never shown to the user")
        store.send("u3", in: thread); await waitUntilIdle(store); await waitForCompaction(store)
        XCTAssertEqual(calls, 2, "Once per hint, not in a loop")
    }

    func testASummaryIsDroppedWhenFoldedHistoryChangesAndKeptWhenTheLatestAnswerIsRegenerated() async throws {
        let (store, transport, _, _) = makeStore()
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"answer\"}\n\nevent: tool\ndata: {\"name\":\"exercise\",\"input\":\(Self.exerciseJSON)}\n\nevent: done\ndata: {}\n\n"]) }
        let thread = store.newThread(bot: "croquis-coach")
        for word in ["u1", "u2", "u3"] { store.send(word, in: thread); await waitUntilIdle(store) }
        let messages = store.messages(thread)
        store.keepSummary(ChatSummary(text: "s", through: messages[1].id), over: nil, thread: thread)
        XCTAssertNotNil(store.summary(of: thread))
        store.regenerate(thread); await waitUntilIdle(store)
        XCTAssertEqual(store.summary(of: thread)?.text, "s", "Regenerating the latest answer keeps it")
        // Finishing an exercise on a folded answer changes folded history.
        let folded = store.messages(thread)[1]
        store.finishExercise(.init(completed: true, seconds: 5, goal: 300), kind: .time, tool: folded.tools[0].id, in: folded.id, thread: thread)
        await waitUntilIdle(store)
        XCTAssertNil(store.summary(of: thread), "The folded part changed")
        XCTAssertNil(store.thread(thread)?.summary)
        // A new conversation starts without one.
        XCTAssertNil(store.summary(of: store.newThread(bot: "croquis-coach")))
    }

    func testAResultArrivingAfterTheConversationMovedOnIsKeptOnlyIfItStillMatches() async throws {
        let (store, transport, _, _) = makeStore()
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"answer\"}\n\nevent: done\ndata: {}\n\n"]) }
        let thread = store.newThread(bot: "croquis-coach")
        for word in ["u1", "u2", "u3"] { store.send(word, in: thread); await waitUntilIdle(store) }
        let messages = store.messages(thread)
        // Built on no summary, but meanwhile another one was stored: not kept.
        store.keepSummary(ChatSummary(text: "first", through: messages[1].id), over: nil, thread: thread)
        store.keepSummary(ChatSummary(text: "late", through: messages[3].id), over: nil, thread: thread)
        XCTAssertEqual(store.summary(of: thread)?.text, "first")
        // Built on the current one: kept. A message that is gone: not kept.
        let current = store.summary(of: thread)
        store.keepSummary(ChatSummary(text: "gone", through: UUID()), over: current, thread: thread)
        XCTAssertEqual(store.summary(of: thread)?.text, "first")
        store.keepSummary(ChatSummary(text: "second", through: messages[3].id), over: current, thread: thread)
        XCTAssertEqual(store.summary(of: thread)?.text, "second")
        // The user went on chatting meanwhile: the request uses what is current.
        XCTAssertEqual(ChatStore.sent(store.messages(thread), summary: store.summary(of: thread)).history.map(\.text), ["u3", "answer"])
    }

    func testTheFixtureServerHintsPastItsWindowAndAnswersCompact() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ChatTests-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let disk = ChatDisk(directory: folder)
        var state = disk.state(); state.noticeAccepted = true; disk.save(state)
        let transport = ChatFixtureTransport(cannedEverything: true)
        let store = ChatStore(client: ChatClient(base: URL(string: "https://chat.test")!, transport: transport),
                              credentials: ChatMemoryCredentials(token: "fixture-token"), disk: disk, locale: { "ko" })
        let thread = store.newThread(bot: "cafe-haru")
        for i in 0..<5 {
            store.send("hello \(i)", in: thread)
            for _ in 0..<600 where store.sendingThread != nil { try? await Task.sleep(for: .milliseconds(10)) }
            await waitForCompaction(store)
        }
        XCTAssertEqual(transport.device.compactions, 1, "The fifth request (9 messages) is past the fixture's window of 8")
        XCTAssertTrue(store.summary(of: thread)?.text.hasPrefix("Fixture summary #1") == true)
    }

    func testTheCompactRequestIsShapedLikeChatAndSizeChecked() throws {
        let folded: [ChatMessage] = [.init(role: .user, text: "hi"), .init(role: .assistant, text: "hello {{user}}", tools: [.init(name: "choices", input: .object(["options": .array([.string("a")])]))])]
        let request = try XCTUnwrap(ChatCompactRequest.make(bot: "b", locale: "ko", user: " 민수 ", summary: "before", folded: folded))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(body["user"] as? String, "민수")
        XCTAssertEqual((body["summary"] as? [String: Any])?["text"] as? String, "before")
        XCTAssertEqual((body["messages"] as? [[String: Any]])?.last?["text"] as? String, "hello 민수")
        XCTAssertNil(ChatCompactRequest.make(bot: "b", locale: "ko", user: nil, summary: nil, folded: []))
        let huge = Array(repeating: ChatMessage(role: .assistant, text: String(repeating: "x", count: 10_000)), count: 8)
        XCTAssertNil(ChatCompactRequest.make(bot: "b", locale: "ko", user: nil, summary: nil, folded: huge), "Too large: the conversation goes on trimmed")
        let chat = try XCTUnwrap(ChatWireRequest.make(bot: "b", locale: "ko", summary: "s", history: [.init(role: .user, text: "hi")]))
        XCTAssertEqual(chat.summary?.text, "s")
        XCTAssertNil(try XCTUnwrap(ChatWireRequest.make(bot: "b", locale: "ko", summary: "  ", history: [.init(role: .user, text: "hi")])).summary)
    }

    // MARK: Helpers

    static let exerciseJSON = #"{"title":"명암 3단계 크로키","instruction":"밝은 면, 중간, 그림자만 칠해 보세요.","tags":["solo","monochrome","chiaroscuro"],"goal":{"kind":"time","value":300}}"#
    static var exerciseInput: ChatJSON { try! JSONDecoder().decode(ChatJSON.self, from: Data(exerciseJSON.utf8)) }

    func testAnExerciseCarriesItsOwnAnswersForDoneAndSkip() throws {
        let json = #"{"title":"손 떼기","instruction":"","tags":["feet"],"goal":{"kind":"time","value":30},"done_replies":[" 다 참았어. ","다 참았어.","거의 쌀 뻔했어.","더 줘."],"skip_replies":["못 참겠어.","싫어."]}"#
        let card = try XCTUnwrap(ChatExercise(try JSONDecoder().decode(ChatJSON.self, from: Data(json.utf8))))
        XCTAssertEqual(card.replies(completed: true), ["다 참았어.", "거의 쌀 뻔했어.", "더 줘."], "Trimmed, repeats dropped")
        XCTAssertEqual(card.replies(completed: false), ChatExerciseText.replies(completed: false), "Too few: the app's own")
        XCTAssertEqual(ChatExerciseText.replies(completed: false).count, 3)
        XCTAssertNotEqual(ChatExerciseText.replies(completed: true), ChatExerciseText.replies(completed: false))
        let plain = try XCTUnwrap(ChatExercise(Self.exerciseInput))
        XCTAssertNil(plain.doneReplies)
        XCTAssertEqual(plain.replies(completed: true), ChatExerciseText.replies(completed: true))
    }

    /// §13: a censor tool is made once as the answer is kept; its result is the settings after it, and Undo tells the model.
    func testACensorToolIsMadeOnceAndCanBeUndone() async throws {
        let (store, transport, _, _) = makeStore()
        let input = #"{"censor":"same","layer":"eyes","layer_on":"same","mode":"same","effect":"black","area":"circle","strength":"same","margin":"same","words":"CENSORED","parts_on":[],"parts_off":[],"move":"same","reset":false}"#
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"바꿨어요\"}\n\n", "event: tool\ndata: {\"name\":\"censor\",\"input\":\(input)}\n\n", "event: done\ndata: {}\n\n"]) }
        var made: [ChatJSON] = []
        store.censor = { _, json in
            made.append(json)
            return ("Censor off. Layers…", ChatCensorRecord(before: CensorSettings(), needsModels: false))
        }
        let thread = store.newThread(bot: "croquis-coach")
        store.send("눈은 검정 원으로", in: thread); await waitUntilIdle(store)
        let answer = try XCTUnwrap(store.messages(thread).last)
        XCTAssertEqual(made.count, 1)
        XCTAssertEqual(answer.tools.first?.result, "Censor off. Layers…")
        XCTAssertNotNil(answer.tools.first?.censor)
        store.undoCensor("The person undid this change.", tool: answer.tools[0].id, in: answer.id, thread: thread)
        let undone = try XCTUnwrap(store.messages(thread).last?.tools.first)
        XCTAssertEqual(undone.censor?.undone, true)
        XCTAssertEqual(undone.result, "The person undid this change.")
        XCTAssertEqual(made.count, 1, "Undo does not make the change again")

        // Without the environment's hook the result says nothing was changed.
        store.censor = nil
        store.send("다시", in: thread); await waitUntilIdle(store)
        XCTAssertEqual(store.messages(thread).last?.tools.first?.result, "Not changed: this app could not read the change.")
        XCTAssertTrue(ChatCapability.known.contains("censor"), "A bot with the censor tool does not ask for an update")
    }

    /// §13.3: the censor line goes only to a bot with a censor tool, at most 300 characters.
    func testTheCensorLineGoesOnlyToBotsWithACensorTool() async throws {
        let history = [ChatMessage(role: .user, text: "hi")]
        func body(_ request: ChatWireRequest?) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(XCTUnwrap(request))) as? [String: Any])
        }
        XCTAssertEqual(try body(ChatWireRequest.make(bot: "b", locale: "ko", censorState: String(repeating: "x", count: 400), history: history))["censorState"] as? String,
                       String(repeating: "x", count: 300))
        XCTAssertNil(try body(ChatWireRequest.make(bot: "b", locale: "ko", history: history))["censorState"])
        let (store, transport, _, _) = makeStore()
        var sent: [Any?] = []
        transport.sse = { request in
            sent.append((try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])?["censorState"])
            return (200, ["event: done\ndata: {}\n\n"])
        }
        store.censorState = { "Image censor on, preset standard." }
        let thread = store.newThread(bot: "croquis-coach")
        store.send("a", in: thread); await waitUntilIdle(store)
        XCTAssertEqual(sent.count, 1)
        XCTAssertNil(sent.first ?? nil, "This bot has no censor tool")
        XCTAssertTrue(ChatCapability.known.contains("censor_preset"), "A bot with the preset tool does not ask for an update")
        XCTAssertTrue(ChatCapability.known.contains("censor_lock"), "A bot with the lock tool does not ask for an update")
    }

    private func makeStore(token: String? = "tok") -> (ChatStore, StubChatTransport, ChatMemoryCredentials, ChatDisk) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ChatTests-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let disk = ChatDisk(directory: folder)
        var state = disk.state(); state.noticeAccepted = true; disk.save(state)
        let transport = StubChatTransport()
        let credentials = ChatMemoryCredentials(token: token)
        let store = ChatStore(client: ChatClient(base: URL(string: "https://chat.test")!, transport: transport), credentials: credentials, disk: disk, locale: { "ko" })
        return (store, transport, credentials, disk)
    }

    private func waitUntilIdle(_ store: ChatStore, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            await Task.yield()
            if store.sendingThread == nil { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The answer never finished", file: file, line: line)
    }

    private func waitForCompaction(_ store: ChatStore, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            await Task.yield()
            if store.compacting.isEmpty { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The compaction never finished", file: file, line: line)
    }

    private func assertThrows(_ expected: ChatError, _ message: String = "", file: StaticString = #filePath, line: UInt = #line, _ run: () async throws -> Void) async {
        do { try await run(); XCTFail("No error. \(message)", file: file, line: line) }
        catch { XCTAssertEqual(error as? ChatError, expected, message, file: file, line: line) }
    }

    @MainActor func testHerLineIsNeverBlankAndALongOneKeepsItsEnd() {
        let exercise = ChatToolCall(name: "exercise", input: .object(["title": .string("계속 만져"), "instruction": .string("손 멈추지 마."),
                                                                     "tags": .array([.string("ahegao")]),
                                                                     "goal": .object(["kind": .string("time"), "value": .number(120)])]))
        let toolsOnly = ChatMessage(role: .assistant, text: "  ", tools: [exercise])
        let spoken = ChatPet.spoken(toolsOnly, display: { $0 })
        XCTAssertEqual(spoken, "계속 만져 손 멈추지 마.", "an answer of tools alone says its task")
        XCTAssertEqual(ChatPet.spoken(ChatMessage(role: .assistant, text: "후후"), display: { $0 }), "후후")
        let long = String(repeating: "가나다 ", count: 60) + "끝까지 들어."
        let tail = ChatPet.tail(long)
        XCTAssertTrue(tail.hasPrefix("…"))
        XCTAssertTrue(tail.hasSuffix("끝까지 들어."), "the start is cut, the end stays")
        XCTAssertLessThanOrEqual(tail.count, 111)
        XCTAssertEqual(ChatPet.tail("짧아"), "짧아")
    }
}

/// Canned HTTP for the client: `respond` for JSON calls, `stream` for the SSE call (status and body pieces).
final class StubChatTransport: ChatTransport, @unchecked Sendable {
    var respond: (URLRequest) throws -> (Int, String) = { _ in (404, #"{"error":"not_found"}"#) }
    var sse: (URLRequest) throws -> (Int, [String]) = { _ in (404, [#"{"error":"not_found"}"#]) }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, body) = try respond(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func stream(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let (status, pieces) = try sse(request)
        let body = AsyncThrowingStream<Data, Error> { continuation in
            for piece in pieces { continuation.yield(Data(piece.utf8)) }
            continuation.finish()
        }
        return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, body)
    }
}

/// A proof made of fixed values.
struct StubDeviceProver: DeviceProver {
    var isAvailable = true
    func proof(for challenge: String) async throws -> DeviceProof {
        DeviceProof(challenge: challenge, keyId: "key", attestation: "YXR0", deviceToken: "dG9r")
    }
}

/// AI translation through the chat server (cloud-translation.md).
@MainActor final class CloudTranslationTests: XCTestCase {
    private func translator(_ transport: StubChatTransport, own: CloudTranslationOwnKey? = nil,
                            credentials: ChatMemoryCredentials = ChatMemoryCredentials(token: "dev.tok"), server: Bool = true,
                            prover: any DeviceProver = StubDeviceProver()) -> CloudTranslator {
        let base = URL(string: "https://chat.test")!
        return CloudTranslator(client: CloudTranslationClient(base: base, transport: transport, anthropic: URL(string: "https://anthropic.test/v1/messages")!),
                               chat: ChatClient(base: base, transport: transport), credentials: credentials, ownKey: { own }, serverEnabled: { server },
                               prover: prover)
    }

    /// 2026-12-06 (d): the status carries the device's tier, the ladder (base first) and the limited-time end; after the
    /// end the base applies again.
    func testTiersAndTheLimitedTimeBenefitAreRead() async throws {
        let transport = StubChatTransport()
        transport.respond = { _ in
            (200, #"{"enabled":true,"model":"claude-haiku-5-5","tier":"테스터","rank":"tester","batchPages":3,"verified":false,"attest":{"mode":"off"},"pages":{"weekly":500,"weeklyLeft":480,"resetsAt":"2026-12-06T15:00:00Z","unlimitedUntil":null,"daily":75,"shared":0,"sharedMax":100,"base":{"weekly":200,"daily":29},"benefitUntil":"2027-02-28T15:00:00Z"},"ranks":[{"rank":"base","label":"","weekly":200,"daily":29,"shared":0,"until":null},{"rank":"tester","label":"테스터","weekly":500,"daily":75,"shared":100,"until":"2027-02-28T15:00:00Z"},{"rank":"admin","label":"관리자","weekly":5000,"daily":715,"shared":0,"until":null}]}"#)
        }
        let service = translator(transport)
        await service.refresh()
        let status = try XCTUnwrap(service.status)
        XCTAssertEqual(status.rank, "tester")
        XCTAssertEqual(status.ranks.map(\.kind), [.base, .tester, .admin])
        XCTAssertEqual(status.ranks[1].until, ChatDate.parse("2027-02-28T15:00:00Z"))
        XCTAssertNil(status.ranks[2].until)
        XCTAssertEqual(status.pages?.base, CloudTranslationPages.Base(weekly: 200, daily: 29))
        let end = try XCTUnwrap(status.pages?.benefitUntil)
        XCTAssertTrue(status.pages?.hasBenefit(at: end.addingTimeInterval(-1)) == true)
        XCTAssertFalse(status.pages?.hasBenefit(at: end) == true)
        XCTAssertFalse(status.wantsProof)
        XCTAssertNotEqual(status.ranks[1].title, "")
        XCTAssertNotEqual(status.ranks[1].who, "")
        // The last day shown is the day before an end at 00:00 KST.
        XCTAssertEqual(status.ranks[1].lastDay, end.addingTimeInterval(-1))
        // An older server sends none of it.
        let old = try JSONDecoder().decode(CloudTranslationPages.self, from: Data(#"{"weekly":300,"weeklyLeft":12}"#.utf8))
        XCTAssertNil(old.base)
        XCTAssertNil(old.benefitUntil)
    }

    /// The server asks for a proof (soft or required): a challenge, the proof, then the device is verified with its first
    /// pages. Tried once a launch, never while proofs are off; a refused page says why.
    func testTheDeviceProvesItselfOnceWhenTheServerAsks() async throws {
        let transport = StubChatTransport()
        var paths: [String] = []
        var sent: [String: Any] = [:]
        var verifiedAnswer = true
        transport.respond = { request in
            paths.append(request.url?.path ?? "")
            switch request.url?.path {
            case "/v1/attest/challenge": return (200, #"{"challenge":"1.abc.mac"}"#)
            case "/v1/attest":
                sent = self.body(request)
                return verifiedAnswer ? (200, #"{"verified":true,"fresh":true,"pages":{"weekly":200,"weeklyLeft":200,"daily":29}}"#)
                    : (200, #"{"verified":false,"reason":"unavailable"}"#)
            case "/v1/translate": return (429, #"{"error":"unverified"}"#)
            default: return (200, #"{"enabled":true,"tier":"","verified":false,"attest":{"mode":"soft"},"pages":{"weekly":200,"weeklyLeft":0,"daily":29}}"#)
            }
        }
        let service = translator(transport)
        await service.refresh()
        XCTAssertEqual(paths, ["/v1/translation", "/v1/attest/challenge", "/v1/attest"])
        XCTAssertEqual(sent["platform"] as? String, "ios")
        XCTAssertEqual(sent["challenge"] as? String, "1.abc.mac")
        XCTAssertEqual(sent["keyId"] as? String, "key")
        XCTAssertEqual(sent["attestation"] as? String, "YXR0")
        XCTAssertEqual(sent["deviceToken"] as? String, "dG9r")
        XCTAssertEqual(service.status?.verified, true)
        XCTAssertEqual(service.pages?.weeklyLeft, 200)
        XCTAssertEqual(service.status?.attestMode, "soft")

        // Not verified (the server can't check yet): not tried again this launch.
        paths = []; verifiedAnswer = false
        let other = translator(transport)
        await other.refresh()
        await other.refresh()
        XCTAssertEqual(paths, ["/v1/translation", "/v1/attest/challenge", "/v1/attest", "/v1/translation"])
        XCTAssertEqual(other.status?.verified, false)

        // Proofs off: nothing is sent.
        paths = []
        transport.respond = { request in
            paths.append(request.url?.path ?? "")
            return (200, #"{"enabled":true,"tier":"","verified":false,"attest":{"mode":"off"},"pages":{"weekly":200,"weeklyLeft":5,"daily":29}}"#)
        }
        await translator(transport).refresh()
        XCTAssertEqual(paths, ["/v1/translation"])

        // An unproved device's new page: the reason, and the device may translate it instead.
        transport.respond = { _ in (429, #"{"error":"unverified"}"#) }
        do {
            _ = try await translator(transport).translate(CloudTranslationRequest(lines: ["x"], target: "ko"))
            XCTFail("unverified expected")
        } catch let error as CloudTranslationError {
            XCTAssertEqual(error, .unverified)
            XCTAssertTrue(error.allowsDeviceFallback)
            XCTAssertNotEqual(error.errorDescription, CloudTranslationError.off.errorDescription)
        }
    }

    /// Claude AI Translation switched off (Settings → Language & Translation): the reader's session has no server service,
    /// the device translates (Apple Intelligence, then the standard translation), and nothing asks the server: not the
    /// week's pages, not shared pages, not a report.
    func testSwitchedOffNothingGoesToTheServerAndTheDeviceTranslates() async throws {
        let transport = StubChatTransport()
        var calls = 0
        transport.respond = { request in
            calls += 1
            XCTFail("nothing may be sent with Claude AI Translation off: \(request.url?.absoluteString ?? "")")
            return (500, "{}")
        }
        let cloud = translator(transport, server: false)
        XCTAssertFalse(cloud.isAvailable)
        XCTAssertEqual(cloud.batchPages, 1)
        var asked = 0
        let model: @MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation? = { sources, _, _ in
            asked += 1
            return ReaderImprovedTranslation(entries: sources.indices.map { (id: $0 + 1, text: "기기 번역") }, terms: [])
        }
        let session = ReaderTranslationSession(model: model, cloud: cloud)
        XCTAssertFalse(session.usesCloudForTests)
        XCTAssertTrue(session.switchedOffForTests)
        let lines = try await session.translateForTests(["先生、本当にすごいです"], target: "ko", index: 0)
        XCTAssertEqual(lines, ["기기 번역"])
        XCTAssertEqual(asked, 1, "Apple Intelligence translated the page")
        // Apple Intelligence leaves the page empty: the standard translation takes it, as when the server can't.
        let empty = ReaderTranslationSession(model: { sources, _, _ in ReaderImprovedTranslation(entries: sources.indices.map { (id: $0 + 1, text: "") }, terms: []) },
                                             cloud: cloud)
        defer { ReaderTranslationSession.standardTranslationForTests = nil }
        ReaderTranslationSession.standardTranslationForTests = { $0.map { _ in "표준 번역" } }
        let standard = try await empty.translateForTests(["先生、本当にすごいです"], target: "ko", index: 0)
        XCTAssertEqual(standard, ["표준 번역"])
        XCTAssertFalse(empty.canReport("any"))

        await cloud.refresh()
        XCTAssertNil(cloud.status, "the week's pages are not asked for")
        let shared = await cloud.sharedPages(work: 7, target: "ko", source: "japanese", effects: false)
        XCTAssertEqual(shared, 0)
        do { _ = try await cloud.report(id: "a1", kind: .inaccurate); XCTFail("reports go nowhere") } catch {}
        do { _ = try await cloud.translatedBatch([CloudTranslationRequest(lines: ["一"], target: "ko")]); XCTFail("batches go nowhere") } catch {}
        XCTAssertEqual(calls, 0)
    }

    /// Switched off with the reader's own key: the page goes from the device straight to the key's service with the prompt
    /// built on the device (never to TEGNAL's server); works the server keeps from the model are kept from it here too.
    func testSwitchedOffAnOwnKeySendsStraightToItsServiceWithTheLocalPrompt() async throws {
        let transport = StubChatTransport()
        var hosts: [String] = []
        var sent: [String: Any] = [:]
        transport.respond = { request in
            hosts.append(request.url?.host ?? "")
            sent = self.body(request)
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-own")
            let data = try JSONSerialization.data(withJSONObject: ["stop_reason": "end_turn", "content": [["type": "text", "text": #"{"translations":["안녕"]}"#]]])
            return (200, String(decoding: data, as: UTF8.self))
        }
        let cloud = translator(transport, own: CloudTranslationOwnKey(provider: .anthropic, key: "sk-own", model: "claude-own"), server: false)
        XCTAssertTrue(cloud.isAvailable)
        XCTAssertFalse(cloud.usesServer)
        let session = ReaderTranslationSession(cloud: cloud)
        XCTAssertTrue(session.usesCloudForTests)
        let (lines, id) = try await cloud.translated(CloudTranslationRequest(lines: ["こんにちは"], target: "ko", source: "japanese", work: 3, page: 1,
                                                                             context: [(source: "前", translation: "앞")]))
        XCTAssertEqual(lines, ["안녕"])
        XCTAssertNil(id)
        XCTAssertEqual(hosts, ["anthropic.test"])
        XCTAssertEqual(sent["model"] as? String, "claude-own")
        let system = ((sent["system"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(system.contains("You translate Japanese comics into natural Korean"), system)
        XCTAssertTrue(system.contains("반말"), "the Korean note follows")
        let user = ((sent["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        XCTAssertEqual(user, "Previous pages:\n前 → 앞\n\nThis page:\n1. こんにちは")
        XCTAssertNil(sent["work"], "the work's number stays on the device")

        // No work is held back by its tags here: the page goes to the reader's own service whatever the work is tagged.
        _ = try await cloud.translated(CloudTranslationRequest(lines: ["こんにちは"], target: "ko", tags: ["female:Lolicon"]))
        XCTAssertEqual(hosts.count, 2)
    }

    private func body(_ request: URLRequest) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
    }

    func testAPageGoesToTheServerWithItsWorkAndContext() async throws {
        let transport = StubChatTransport()
        var sent: [String: Any] = [:]
        transport.respond = { request in
            XCTAssertEqual(request.url?.path, "/v1/translate")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dev.tok")
            sent = self.body(request)
            return (200, #"{"translations":["안녕","좋아♡"],"cached":false,"pages":{"weekly":200,"weeklyLeft":199,"resetsAt":"2026-12-06T15:00:00Z","unlimitedUntil":"2026-12-06T00:00:00Z"}}"#)
        }
        let service = translator(transport)
        let list = try await service.translate(CloudTranslationRequest(lines: ["こんにちは", "好きッ♡"], target: "ko", source: "japanese", work: 3757937, page: 4,
                                                                        tags: ["female:big breasts"],
                                                                        context: [(source: "前", translation: "앞"), (source: "ドキドキ", translation: ""), (source: "OK", translation: "OK")],
                                                                        effects: true))
        XCTAssertEqual(list, ["안녕", "좋아♡"])
        XCTAssertEqual(sent["work"] as? Int, 3757937)
        XCTAssertEqual(sent["page"] as? Int, 4)
        XCTAssertEqual(sent["source"] as? String, "japanese")
        XCTAssertEqual(sent["own"] as? Bool, false)
        // Lines left as drawn are not sent as context.
        XCTAssertEqual((sent["context"] as? [[String: String]])?.map { $0["translation"] }, ["앞"])
        XCTAssertEqual(sent["effects"] as? Bool, true)
        XCTAssertEqual(service.pages?.weeklyLeft, 199)
        XCTAssertEqual(service.pages?.isUnlimited(at: ChatDate.parse("2026-12-05T00:00:00Z")!), true)
        XCTAssertEqual(service.pages?.isUnlimited(at: ChatDate.parse("2026-12-06T00:00:01Z")!), false)
    }

    func testServerAnswersBecomeErrorsThatSayWhatHappened() async {
        let transport = StubChatTransport()
        let cases: [(Int, String, CloudTranslationError)] = [
            (429, #"{"error":"pages","pages":{"weekly":200,"weeklyLeft":0,"resetsAt":"2026-12-06T15:00:00Z"}}"#, .pagesUsedUp(ChatDate.parse("2026-12-06T15:00:00Z"))),
            (429, #"{"error":"pages","pages":{"weekly":300,"weeklyLeft":0,"resetsAt":"2026-12-06T15:00:00Z","daily":40,"shared":0,"sharedMax":100}}"#,
             .pagesUsedUp(ChatDate.parse("2026-12-06T15:00:00Z"), daily: 40)),
            (429, #"{"error":"budget"}"#, .budget),
            (422, #"{"error":"refused"}"#, .refused),
            (403, #"{"error":"blocked"}"#, .blocked),
            (404, #"{"error":"off"}"#, .off),
            (502, #"{"error":"upstream"}"#, .server),
        ]
        for (status, answer, expected) in cases {
            transport.respond = { _ in (status, answer) }
            do {
                _ = try await translator(transport).translate(CloudTranslationRequest(lines: ["x"], target: "ko"))
                XCTFail("\(expected) expected")
            } catch let error as CloudTranslationError {
                XCTAssertEqual(error, expected)
            } catch { XCTFail("\(error)") }
        }
        XCTAssertTrue(CloudTranslationError.pagesUsedUp(nil).allowsDeviceFallback)
        XCTAssertFalse(CloudTranslationError.ownKey("x").allowsDeviceFallback)
    }

    /// Pages refilled each day (2026-12-06): the daily amount and the pages given back for sharing are read, the used-up
    /// message says how many come back, and a server that counts weeks still reads as before.
    func testDailyPagesAreReadAndTheUsedUpMessageSaysHowManyComeBack() throws {
        let daily = try JSONDecoder().decode(CloudTranslationPages.self, from: Data(#"{"weekly":300,"weeklyLeft":12,"resetsAt":"2026-12-06T15:00:00Z","unlimitedUntil":null,"daily":40,"shared":7,"sharedMax":100}"#.utf8))
        XCTAssertEqual(daily, CloudTranslationPages(weekly: 300, weeklyLeft: 12, resetsAt: ChatDate.parse("2026-12-06T15:00:00Z"), daily: 40, shared: 7, sharedMax: 100))
        let weekly = try JSONDecoder().decode(CloudTranslationPages.self, from: Data(#"{"weekly":200,"weeklyLeft":3}"#.utf8))
        XCTAssertNil(weekly.daily)
        XCTAssertNil(weekly.sharedMax)
        let message = try XCTUnwrap(CloudTranslationError.pagesUsedUp(Date(timeIntervalSince1970: 1_796_569_200), daily: 40).errorDescription)
        XCTAssertTrue(message.contains("40"), message)
        XCTAssertNotEqual(message, CloudTranslationError.pagesUsedUp(Date(timeIntervalSince1970: 1_796_569_200)).errorDescription)
    }

    func testAnUnknownDeviceRegistersAndAStaleTokenIsReplacedOnce() async throws {
        let transport = StubChatTransport()
        var redeemed = 0, tried = 0
        transport.respond = { request in
            if request.url?.path == "/v1/redeem" { redeemed += 1; return (200, #"{"token":"dev.new\#(redeemed)","unlocked":false}"#) }
            tried += 1
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer dev.new1" ? (401, #"{"error":"token"}"#) : (200, #"{"translations":["a"]}"#)
        }
        let credentials = ChatMemoryCredentials(token: nil)
        let list = try await translator(transport, credentials: credentials).translate(CloudTranslationRequest(lines: ["x"], target: "ko"))
        XCTAssertEqual(list, ["a"])
        XCTAssertEqual(redeemed, 2)
        XCTAssertEqual(tried, 2)
        XCTAssertEqual(credentials.token, "dev.new2")
    }

    func testAnOwnKeySendsTheServersRequestToAnthropicFromTheDevice() async throws {
        let transport = StubChatTransport()
        var anthropic: URLRequest?
        transport.respond = { request in
            if request.url?.host == "anthropic.test" {
                anthropic = request
                return (200, #"{"stop_reason":"end_turn","content":[{"type":"text","text":"{\"translations\":[\"가자\"]}"}]}"#)
            }
            XCTAssertEqual(self.body(request)["own"] as? Bool, true)
            return (200, #"{"request":{"model":"claude-haiku-5-5","max_tokens":4000,"messages":[]}}"#)
        }
        let list = try await translator(transport, own: CloudTranslationOwnKey(key: "sk-ant-test", workspace: "wrkspc_1")).translate(CloudTranslationRequest(lines: ["行こうッ"], target: "ko"))
        XCTAssertEqual(list, ["가자"])
        XCTAssertEqual(anthropic?.value(forHTTPHeaderField: "x-api-key"), "sk-ant-test")
        XCTAssertEqual(anthropic?.value(forHTTPHeaderField: "anthropic-workspace-id"), "wrkspc_1")
        XCTAssertEqual(anthropic?.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertEqual((try? JSONSerialization.jsonObject(with: anthropic?.httpBody ?? Data())) as? NSDictionary,
                       ["model": "claude-haiku-5-5", "max_tokens": 4000, "messages": []] as NSDictionary)

        transport.respond = { request in
            request.url?.host == "anthropic.test" ? (401, #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)
                : (200, #"{"request":{"model":"claude-haiku-5-5"}}"#)
        }
        do {
            _ = try await translator(transport, own: CloudTranslationOwnKey(key: "bad")).translate(CloudTranslationRequest(lines: ["x"], target: "ko"))
            XCTFail("own key error expected")
        } catch let error as CloudTranslationError { XCTAssertEqual(error, .ownKey("invalid x-api-key")) }
    }

    private static let serverRequest = #"{"request":{"model":"claude-haiku-5-5","max_tokens":4000,"system":[{"type":"text","text":"You translate."}],"messages":[{"role":"user","content":"This page:\n1. 好き"}]}}"#

    /// ChatGPT and Hugging Face get the server's prompt as chat messages; ChatGPT answers the JSON schema, a refusal is a
    /// refusal; the model the reader chose is used.
    func testOtherServicesGetTheServersPromptInTheirOwnFormat() async throws {
        let transport = StubChatTransport()
        var sent: [URLRequest] = []
        var answer = #"{"choices":[{"finish_reason":"stop","message":{"content":"```json\n{\"translations\":[\"좋아\"]}\n```"}}]}"#
        transport.respond = { request in
            guard request.url?.host != "chat.test" else { return (200, Self.serverRequest) }
            sent.append(request)
            return (200, answer)
        }
        let page = CloudTranslationRequest(lines: ["好き"], target: "ko")
        let openai = translator(transport, own: CloudTranslationOwnKey(provider: .openai, key: "sk-o", model: "gpt-test"))
        let value1 = try await openai.translate(page)
        XCTAssertEqual(value1, ["좋아"])
        XCTAssertEqual(sent[0].url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Authorization"), "Bearer sk-o")
        let body = body(sent[0])
        XCTAssertEqual(body["model"] as? String, "gpt-test")
        let messages = body["messages"] as? [[String: String]] ?? []
        XCTAssertTrue(messages.first?["content"]?.hasPrefix("You translate.") ?? false)
        XCTAssertTrue(messages.first?["content"]?.contains("Answer only with JSON") ?? false)
        XCTAssertEqual(messages.last?["content"], "This page:\n1. 好き")
        XCTAssertNotNil(body["response_format"])

        let hf = translator(transport, own: CloudTranslationOwnKey(provider: .huggingface, key: "hf_x", model: nil))
        let value2 = try await hf.translate(page)
        XCTAssertEqual(value2, ["좋아"])
        XCTAssertEqual(sent[1].url?.host, "router.huggingface.co")
        XCTAssertEqual(self.body(sent[1])["model"] as? String, CloudTranslationProvider.huggingface.defaultModel)

        answer = #"{"choices":[{"finish_reason":"stop","message":{"content":null,"refusal":"I can't help with that."}}]}"#
        sent.removeAll()
        do { _ = try await openai.translate(page); XCTFail("refused") } catch let error as CloudTranslationError { XCTAssertEqual(error, .refused) }
        XCTAssertEqual(sent.count, 4, "asked again three times")
    }

    func testGeminiAndDeepL() async throws {
        let transport = StubChatTransport()
        var sent: [URLRequest] = []
        var answer = #"{"candidates":[{"finishReason":"STOP","content":{"parts":[{"text":"{\"translations\":[\"좋아\"]}"}]}}]}"#
        transport.respond = { request in
            guard request.url?.host != "chat.test" else { return (200, Self.serverRequest) }
            sent.append(request)
            return (200, answer)
        }
        let page = CloudTranslationRequest(lines: ["好き"], target: "ko", source: "japanese", context: [(source: "前", translation: "앞")])
        let gemini = translator(transport, own: CloudTranslationOwnKey(provider: .gemini, key: "AIza", model: "gemini-test"))
        let value3 = try await gemini.translate(page)
        XCTAssertEqual(value3, ["좋아"])
        XCTAssertEqual(sent[0].url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/gemini-test:generateContent")
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "x-goog-api-key"), "AIza")
        answer = #"{"promptFeedback":{"blockReason":"PROHIBITED_CONTENT"}}"#
        do { _ = try await gemini.translate(page); XCTFail("refused") } catch let error as CloudTranslationError { XCTAssertEqual(error, .refused) }

        sent.removeAll()
        answer = #"{"translations":[{"detected_source_language":"JA","text":"좋아ッ"}]}"#
        let deepl = translator(transport, own: CloudTranslationOwnKey(provider: .deepl, key: "abc:fx"))
        let value4 = try await deepl.translate(page)
        XCTAssertEqual(value4, ["좋아"])
        XCTAssertEqual(sent[0].url?.absoluteString, "https://api-free.deepl.com/v2/translate")
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Authorization"), "DeepL-Auth-Key abc:fx")
        let body = body(sent[0])
        XCTAssertEqual(body["text"] as? [String], ["好き"])
        XCTAssertEqual(body["target_lang"] as? String, "KO")
        XCTAssertEqual(body["source_lang"] as? String, "JA")
        XCTAssertEqual(body["context"] as? String, "前")
        XCTAssertEqual(CloudTranslationClient.deepLTarget("en-US"), "EN-US")
        XCTAssertEqual(CloudTranslationClient.deepLTarget("zh-Hant"), "ZH-HANT")
        XCTAssertEqual(CloudTranslationClient.deepLTarget("pt"), "PT-BR")
        answer = #"{"message":"Wrong endpoint. Use https://api.deepl.com"}"#
        transport.respond = { request in request.url?.host == "chat.test" ? (200, Self.serverRequest) : (403, answer) }
        do { _ = try await deepl.translate(page); XCTFail("error") } catch let error as CloudTranslationError {
            XCTAssertEqual(error, .ownKey("Wrong endpoint. Use https://api.deepl.com"))
        }
    }

    /// The model list is read from the service for the key: text models only, newest first.
    func testEachServiceListsItsModels() async throws {
        let transport = StubChatTransport()
        var asked: [URLRequest] = []
        transport.respond = { request in
            asked.append(request)
            switch request.url?.host {
            case "api.openai.com": return (200, #"{"data":[{"id":"gpt-old","created":1},{"id":"gpt-new","created":3},{"id":"gpt-audio-mini","created":4},{"id":"text-embedding-3","created":5}]}"#)
            case "generativelanguage.googleapis.com": return (200, #"{"models":[{"name":"models/gemini-x-flash","displayName":"Gemini X Flash","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-embedding-1","supportedGenerationMethods":["embedContent"]},{"name":"models/gemini-x-flash-image","supportedGenerationMethods":["generateContent"]}]}"#)
            case "anthropic.test": return (200, #"{"data":[{"id":"claude-a","display_name":"Claude A","created_at":"x"}]}"#)
            default: return (401, #"{"error":"Invalid credentials in Authorization header"}"#)
            }
        }
        let service = translator(transport)
        let value5 = try await service.models(for: CloudTranslationOwnKey(provider: .openai, key: "k")).map(\.id)
        XCTAssertEqual(value5, ["gpt-new", "gpt-old"])
        let value6 = try await service.models(for: CloudTranslationOwnKey(provider: .gemini, key: "k"))
        XCTAssertEqual(value6, [CloudTranslationModel(id: "gemini-x-flash", name: "Gemini X Flash")])
        let value7 = try await service.models(for: CloudTranslationOwnKey(provider: .anthropic, key: "k")).map(\.name)
        XCTAssertEqual(value7, ["Claude A"])
        XCTAssertEqual(asked.last?.url?.absoluteString, "https://anthropic.test/v1/models?limit=1000")
        let value8 = try await service.models(for: CloudTranslationOwnKey(provider: .deepl, key: "k"))
        XCTAssertEqual(value8, [])
        do { _ = try await service.models(for: CloudTranslationOwnKey(provider: .huggingface, key: "bad")); XCTFail("error") } catch let error as CloudTranslationError {
            XCTAssertEqual(error, .ownKey("Invalid credentials in Authorization header"))
        }
        // The model chosen for an own Anthropic key replaces the server's.
        let changed = CloudTranslator.withModel(Data(#"{"model":"claude-haiku-5-5","max_tokens":4000}"#.utf8), "claude-a")
        XCTAssertEqual((try? JSONSerialization.jsonObject(with: changed)) as? NSDictionary, ["model": "claude-a", "max_tokens": 4000] as NSDictionary)
    }

    func testLeftoverSmallTsuIsDroppedUnlessTheTargetIsJapanese() {
        XCTAssertEqual(CloudTranslationClient.translations(in: #"{"translations":["좋아ッ♡","가자っ!"]}"#, target: "ko"), ["좋아♡", "가자!"])
        XCTAssertEqual(CloudTranslationClient.translations(in: #"{"translations":["いくッ"]}"#, target: "ja"), ["いくッ"])
        XCTAssertNil(CloudTranslationClient.translations(in: "not json", target: "ko"))
    }

    /// The reader's session sends each page through the service and keeps the previous pages as context.
    func testTheReaderSessionTranslatesThroughTheServerWithThePreviousPage() async throws {
        let transport = StubChatTransport()
        var requests: [[String: Any]] = []
        transport.respond = { request in
            let sent = self.body(request)
            requests.append(sent)
            let lines = sent["lines"] as? [String] ?? []
            let data = try JSONSerialization.data(withJSONObject: ["translations": lines.map { "번역 " + $0 }])
            return (200, String(decoding: data, as: UTF8.self))
        }
        let session = ReaderTranslationSession(cloud: translator(transport))
        XCTAssertTrue(session.usesCloudForTests)
        let first = try await session.translatePageForTests(["Hello there"], target: "ko", index: 0)
        XCTAssertEqual(first, ["번역 Hello there"])
        _ = try await session.translatePageForTests(["Next page"], target: "ko", index: 1)
        XCTAssertEqual((requests.last?["context"] as? [[String: String]])?.first?["source"], "Hello there")
    }

    /// Pages read ahead share one batch call: the first page's context goes once, each page gets its own item, and a page
    /// that leaves without asking does not keep the others waiting. One request alone is answered nil (asked alone).
    func testPagesReadAheadShareOneBatchCall() async throws {
        let transport = StubChatTransport()
        var paths: [String] = []
        var sent: [String: Any] = [:]
        transport.respond = { request in
            paths.append(request.url?.path ?? "")
            sent = self.body(request)
            let data = try JSONSerialization.data(withJSONObject: ["results": [
                ["translations": ["가"], "cached": false, "id": "a1"], ["error": "refused"],
            ], "pages": ["weekly": 200, "weeklyLeft": 198]])
            return (200, String(decoding: data, as: UTF8.self))
        }
        let cloud = translator(transport)
        let batch = ReaderCloudBatch(indices: [4, 5, 6], cloud: cloud)
        XCTAssertTrue(batch.includes(5))
        batch.leave(6)
        async let first = batch.answer(4, CloudTranslationRequest(lines: ["一"], target: "ko", work: 7, page: 4, context: [("前", "앞")]))
        async let second = batch.answer(5, CloudTranslationRequest(lines: ["二"], target: "ko", work: 7, page: 5))
        let (a, b) = await (first, second)
        XCTAssertEqual(a, .translated(["가"], cached: false, id: "a1"))
        XCTAssertEqual(b, .failed(.refused))
        XCTAssertEqual(paths, ["/v1/translate/batch"])
        XCTAssertEqual((sent["pages"] as? [[String: Any]])?.compactMap { $0["page"] as? Int }, [4, 5])
        XCTAssertEqual((sent["context"] as? [[String: String]])?.first?["source"], "前")
        XCTAssertNil(sent["lines"])
        XCTAssertEqual(cloud.pages?.weeklyLeft, 198)

        let alone = ReaderCloudBatch(indices: [8, 9], cloud: cloud)
        alone.leave(9)
        let answer = await alone.answer(8, CloudTranslationRequest(lines: ["三"], target: "ko"))
        XCTAssertNil(answer)
        XCTAssertEqual(paths.count, 1)
    }

    /// Claude declines a page: Apple Intelligence stands in, and when it leaves every line empty (explicit pages) the
    /// standard translation fills the page; each step that failed says so once. Without a language pack the error says
    /// which language to download.
    func testADeclinedPageFallsBackToStandardTranslationWhenAppleIntelligenceLeavesItEmpty() async throws {
        let transport = StubChatTransport()
        transport.respond = { _ in (422, #"{"error":"refused"}"#) }
        var asked = 0
        let empty: @MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation? = { sources, _, _ in
            asked += 1
            return ReaderImprovedTranslation(entries: sources.indices.map { (id: $0 + 1, text: "") }, terms: [])
        }
        let session = ReaderTranslationSession(model: empty, cloud: translator(transport))
        defer { ReaderTranslationSession.standardTranslationForTests = nil }
        ReaderTranslationSession.standardTranslationForTests = { $0.map { _ in "선생님, 정말 좋아요" } }
        let lines = try await session.translateForTests(["先生、本当にすごいです"], target: "ko", index: 0)
        XCTAssertEqual(lines, ["선생님, 정말 좋아요"])
        XCTAssertEqual(asked, 1, "Apple Intelligence was tried first")
        XCTAssertEqual(session.message, L10n.text("Apple Intelligence couldn’t translate this page, so the standard translation is used."))
        ReaderTranslationSession.standardTranslationForTests = { _ in nil }
        do {
            _ = try await session.translateForTests(["先生、本当にすごいです"], target: "ko", index: 1)
            XCTFail("nothing could translate the page")
        } catch let error as ReaderStandardTranslationError {
            XCTAssertNotNil(error.errorDescription)
        }
    }

    /// A work kept from Claude for its tags skips Apple Intelligence and goes to the standard translation, with one toast;
    /// later pages are not sent to the server again.
    func testABlockedWorkGoesStraightToStandardTranslation() async throws {
        let transport = StubChatTransport()
        var sent = 0
        transport.respond = { _ in sent += 1; return (403, #"{"error":"blocked"}"#) }
        var asked = 0
        let model: @MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation? = { _, _, _ in
            asked += 1
            return nil
        }
        let session = ReaderTranslationSession(model: model, cloud: translator(transport))
        defer { ReaderTranslationSession.standardTranslationForTests = nil }
        ReaderTranslationSession.standardTranslationForTests = { $0.map { _ in "선생님, 정말 좋아요" } }
        let first = try await session.translateForTests(["先生、本当にすごいです"], target: "ko", index: 0)
        XCTAssertEqual(first, ["선생님, 정말 좋아요"])
        XCTAssertEqual(session.message, L10n.text("This work isn’t sent to AI translation, so the standard translation is used."))
        session.message = nil
        let second = try await session.translateForTests(["次のページ"], target: "ko", index: 1)
        XCTAssertEqual(second, ["선생님, 정말 좋아요"])
        XCTAssertEqual(asked, 0, "Apple Intelligence is skipped")
        XCTAssertEqual(sent, 1, "the server is asked once")
        XCTAssertNil(session.message, "the toast shows once")
    }

    /// Claude's answer can fail the reader's checks (Japanese left in a Korean line): the page goes to the device like a
    /// refusal, so Apple Intelligence translates it and the reader is never told Apple Intelligence failed.
    func testAnUnusableServerAnswerFallsBackToTheDevice() async throws {
        let transport = StubChatTransport()
        transport.respond = { _ in (200, #"{"translations":["こんにちは、元気？",""]}"#) }
        var asked = 0
        let model: @MainActor ([String], String, [ReaderTranslationTerm]) async throws -> ReaderImprovedTranslation? = { sources, _, _ in
            asked += 1
            return ReaderImprovedTranslation(entries: sources.indices.map { (id: $0 + 1, text: $0 == 0 ? "안녕, 잘 지내?" : "") }, terms: [])
        }
        let session = ReaderTranslationSession(model: model, cloud: translator(transport))
        let lines = try await session.translateForTests(["こんにちは、元気？", "ピ"], target: "ko", index: 0)
        XCTAssertEqual(lines, ["안녕, 잘 지내?", ""])
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(session.message, CloudTranslationError.refused.errorDescription)
    }

    func testAWorkCountsItsSharedPagesAndAPageIsReported() async throws {
        let transport = StubChatTransport()
        var asked: [URLRequest] = []
        transport.respond = { request in
            asked.append(request)
            if request.url?.path == "/v1/translation/work" { return (200, #"{"cached":12}"#) }
            return (200, #"{"reported":true}"#)
        }
        let service = translator(transport)
        let count = await service.sharedPages(work: 3757937, target: "ko", source: "japanese", effects: false)
        XCTAssertEqual(count, 12)
        let query = URLComponents(url: asked[0].url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }), ["work": "3757937", "target": "ko", "source": "japanese"])
        let answer = try await service.report(id: String(repeating: "b", count: 64), kind: .inaccurate)
        XCTAssertNil(answer.translations)
        XCTAssertEqual(asked[1].url?.path, "/v1/translate/report")
        XCTAssertEqual(body(asked[1])["kind"] as? String, "inaccurate")
    }

    /// The server translates a reported page again at once: the page is read once more (its new shared translation
    /// answers it) and can be reported again; without a new translation it is reported once.
    func testAReportThatTranslatesThePageAgainLetsItBeReadAndReportedAgain() async throws {
        let transport = StubChatTransport()
        let id = String(repeating: "c", count: 64)
        var reports = 0
        transport.respond = { request in
            if request.url?.path == "/v1/translate/report" {
                reports += 1
                return reports == 1 ? (200, #"{"reported":true,"retried":true,"translations":["다시"],"pages":{"weekly":200,"weeklyLeft":150,"resetsAt":null,"unlimitedUntil":null}}"#)
                    : (200, #"{"reported":true,"retried":false,"error":"pages","pages":{"weekly":200,"weeklyLeft":0,"resetsAt":null,"unlimitedUntil":null}}"#)
            }
            return (200, #"{"translations":["처음"],"id":"\#(id)"}"#)
        }
        let service = translator(transport)
        let answer = try await service.report(id: id, kind: .misread)
        XCTAssertEqual(answer.translations, ["다시"])
        XCTAssertEqual(service.pages?.weeklyLeft, 150)
        let used = try await service.report(id: id, kind: .misread)
        XCTAssertNil(used.translations)
        XCTAssertTrue(used.pagesUsedUp)
    }

    /// With the reader's own key, a refusal or a page of dialogue left empty is asked again (up to three more times).
    func testAnOwnKeyAsksAgainWhenTheModelRefuses() async throws {
        let transport = StubChatTransport()
        var sent = 0
        transport.respond = { request in
            guard request.url?.host == "anthropic.test" else { return (200, #"{"request":{"model":"claude-haiku-5-5"}}"#) }
            sent += 1
            switch sent {
            case 1: return (200, #"{"stop_reason":"refusal","content":[]}"#)
            case 2: return (200, #"{"stop_reason":"end_turn","content":[{"type":"text","text":"{\"translations\":[\"\"]}"}]}"#)
            default: return (200, #"{"stop_reason":"end_turn","content":[{"type":"text","text":"{\"translations\":[\"좋아해요, 선배\"]}"}]}"#)
            }
        }
        let list = try await translator(transport, own: CloudTranslationOwnKey(key: "sk-ant-test")).translate(CloudTranslationRequest(lines: ["ずっと好きでした先輩"], target: "ko"))
        XCTAssertEqual(list, ["좋아해요, 선배"])
        XCTAssertEqual(sent, 3)

        sent = 0
        transport.respond = { request in
            guard request.url?.host == "anthropic.test" else { return (200, #"{"request":{"model":"claude-haiku-5-5"}}"#) }
            sent += 1
            return (200, #"{"stop_reason":"refusal","content":[]}"#)
        }
        do {
            _ = try await translator(transport, own: CloudTranslationOwnKey(key: "sk-ant-test")).translate(CloudTranslationRequest(lines: ["ずっと好きでした先輩"], target: "ko"))
            XCTFail("still refused")
        } catch let error as CloudTranslationError { XCTAssertEqual(error, .refused) }
        XCTAssertEqual(sent, 4)
        XCTAssertFalse(CloudTranslator.silentRefusal(["ドキドキ"], [""]), "sound effects alone")
    }

    /// A work listed in the translation language is read in that edition (translation is not offered).
    func testAnEditionInTheTranslationLanguageIsFound() {
        let work = NativeGallery(id: 1, title: "t", artists: [], language: "japanese", type: "manga", tags: [], pages: [],
                                 versions: [GalleryVersion(id: 2, language: "korean", localName: "한국어"), GalleryVersion(id: 3, language: "english", localName: nil)])
        XCTAssertEqual(work.edition(forTranslationTarget: "ko")?.id, 2)
        XCTAssertEqual(work.edition(forTranslationTarget: "en-US")?.id, 3)
        XCTAssertNil(work.edition(forTranslationTarget: "zh"))
        XCTAssertNil(NativeGallery(id: 4, title: "t", artists: [], language: "korean", type: "manga", tags: [], pages: [],
                                   versions: [GalleryVersion(id: 2, language: "korean", localName: nil)]).edition(forTranslationTarget: "ko"))
    }

    /// Pages used up: the on-device model translates, the server is still asked (shared translations are free), and the
    /// reader is told why once.
    func testWhenPagesRunOutTheDeviceTranslatesAndTheReaderIsToldOnce() async throws {
        let transport = StubChatTransport()
        var asked = 0
        transport.respond = { _ in
            asked += 1
            return (429, #"{"error":"pages","pages":{"weekly":200,"weeklyLeft":0}}"#)
        }
        let session = ReaderTranslationSession(model: { sources, _, _ in
            ReaderImprovedTranslation(entries: sources.enumerated().map { (id: $0.offset + 1, text: "기기 번역 " + $0.element) }, terms: [])
        }, cloud: translator(transport))
        let first = try await session.translatePageForTests(["Hello there"], target: "ko", index: 0)
        XCTAssertEqual(first, ["기기 번역 Hello there"])
        XCTAssertEqual(session.message, CloudTranslationError.pagesUsedUp(nil).localizedDescription)
        session.message = nil
        _ = try await session.translatePageForTests(["Next page"], target: "ko", index: 1)
        XCTAssertNil(session.message)
        XCTAssertEqual(asked, 2)
    }


}
