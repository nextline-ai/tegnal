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
        XCTAssertEqual(ChatEvent(.init(event: "done", data: #"{"remaining":3,"stop":"refusal","extra":1}"#)), .done(remaining: 3, stop: "refusal"))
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
            {"access": "code", "unlocked": true, "dailyLimit": 60, "remaining": 57, "notice": {"ko": "", "en": ""}, "later": [1, 2],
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
        XCTAssertEqual(list.remaining, 57)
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
            ("daily", 429, .daily), ("budget", 429, .budget), ("bot", 404, .bot), ("request", 400, .request), ("upstream", 502, .upstream),
            (nil, 401, .token), ("new_code", 418, .server(418)), (nil, 500, .server(500)),
        ]
        for (code, status, expected) in cases {
            XCTAssertEqual(ChatError.from(code: code, status: status), expected, code ?? "\(status)")
            XCTAssertFalse(expected.localizedDescription.hasPrefix("chat.error."), "\(expected) has a localized message")
        }
        XCTAssertTrue(ChatError.upstream.retryable); XCTAssertTrue(ChatError.offline.retryable)
        XCTAssertFalse(ChatError.daily.retryable); XCTAssertFalse(ChatError.request.retryable)
    }

    func testClientMapsHTTPErrorsStreamEndingsAndLostConnections() async throws {
        let transport = StubChatTransport()
        let client = ChatClient(base: URL(string: "https://chat.test")!, transport: transport)
        transport.respond = { request in
            XCTAssertEqual(request.url?.path, "/v1/redeem")
            return (403, #"{"error":"code"}"#)
        }
        await assertThrows(.badCode) { _ = try await client.redeem(device: "d", code: "wrong") }
        transport.respond = { _ in (200, #"{"token":"t","unlocked":true}"#) }
        let registration = try await client.redeem(device: "d", code: "right")
        XCTAssertEqual(registration, .init(token: "t", unlocked: true))
        transport.respond = { _ in (200, #"{"token":"t"}"#) }
        let older = try await client.redeem(device: "d", code: nil)
        XCTAssertFalse(older.unlocked, "An answer without unlocked reads as not opened")
        transport.respond = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer t")
            return (401, #"{"error":"token"}"#)
        }
        await assertThrows(.token) { _ = try await client.bots(token: "t") }
        transport.respond = { _ in throw URLError(.notConnectedToInternet) }
        await assertThrows(.offline) { _ = try await client.bots(token: "t") }

        let request = try XCTUnwrap(ChatWireRequest.make(bot: "croquis-coach", locale: "en", history: [.init(role: .user, text: "hi")]))
        transport.sse = { _ in (429, [#"{"error":"daily"}"#]) }
        await assertThrows(.daily) { for try await _ in client.chat(token: "t", request: request) {} }
        transport.sse = { _ in (403, [#"{"error":"code"}"#]) }
        await assertThrows(.needsCode, "A tester bot on a device without the code") { for try await _ in client.chat(token: "t", request: request) {} }
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"a\"}\n\n", "event: error\ndata: {\"error\":\"upstream\"}\n\n"]) }
        await assertThrows(.upstream) { for try await _ in client.chat(token: "t", request: request) {} }
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"cut\"}\n\n"]) }
        await assertThrows(.upstream, "A body that ends without done was cut off") { for try await _ in client.chat(token: "t", request: request) {} }
        transport.sse = { _ in (200, ["event: text\ndata: {\"de", "lta\":\"a\"}\n\nevent: ping\ndata: {}\n\nevent: done\ndata: {\"remaining\":2,\"stop\":\"end_turn\"}\n\n"]) }
        var events: [ChatEvent] = []
        for try await event in client.chat(token: "t", request: request) { events.append(event) }
        XCTAssertEqual(events, [.text("a"), .done(remaining: 2, stop: "end_turn")])
    }

    // MARK: Store

    func testTheDeviceRegistersItselfAndTheCodeOpensTesterBots() async throws {
        let (store, transport, credentials, _) = makeStore(token: nil)
        XCTAssertFalse(store.registered)
        var codes: [String?] = []
        var unlocked = false
        transport.respond = { request in
            if request.url?.path == "/v1/bots" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
                let tester = unlocked ? #",{"id":"sketch-buddy","safe":false,"name":"Buddy"}"# : ""
                return (200, #"{"access":"code","unlocked":\#(unlocked),"dailyLimit":60,"remaining":60,"bots":[{"id":"croquis-coach","safe":true,"name":"Coach"}\#(tester)]}"#)
            }
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]
            XCTAssertEqual(body?["device"], credentials.device)
            codes.append(body?["code"])
            if let code = body?["code"] { guard code == "tegnal" else { return (403, #"{"error":"code"}"#) }; unlocked = true }
            return (200, #"{"token":"tok","unlocked":\#(unlocked)}"#)
        }
        await store.refreshBots()
        XCTAssertTrue(store.registered, "Opening the list registers the device without a code")
        XCTAssertEqual(codes, [nil]); XCTAssertEqual(credentials.token, "tok")
        XCTAssertFalse(store.unlocked); XCTAssertEqual(store.list?.bots.map(\.id), ["croquis-coach"])

        let wrong = await store.unlock(code: "wrong")
        XCTAssertFalse(wrong); XCTAssertEqual(store.unlockError, .badCode); XCTAssertFalse(store.unlocked)
        let right = await store.unlock(code: " tegnal ")
        XCTAssertTrue(right); XCTAssertTrue(store.unlocked); XCTAssertNil(store.unlockError)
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
        store.send("hi", to: "sketch-buddy")
        await waitUntilIdle(store)
        XCTAssertEqual(store.failure("sketch-buddy"), .needsCode)
        XCTAssertFalse(ChatError.needsCode.retryable, "Asking again does not help: the code does")
        XCTAssertFalse(store.unlocked)
    }

    func testTheListIsSavedAndShownOffline() async throws {
        let (store, transport, credentials, disk) = makeStore()
        transport.respond = { _ in (200, #"{"access":"code","dailyLimit":60,"remaining":12,"notice":"","bots":[{"id":"croquis-coach","name":"Coach","capabilities":[]}]}"#) }
        await store.refreshBots()
        XCTAssertEqual(store.list?.bots.map(\.id), ["croquis-coach"]); XCTAssertEqual(store.remaining, 12); XCTAssertFalse(store.offline)
        let later = ChatStore(client: store.client, credentials: credentials, disk: disk)
        XCTAssertEqual(later.list?.bots.map(\.id), ["croquis-coach"], "The saved list shows before the server answers")
        transport.respond = { _ in throw URLError(.timedOut) }
        await later.refreshBots()
        XCTAssertTrue(later.offline); XCTAssertEqual(later.listError, .offline); XCTAssertEqual(later.list?.bots.count, 1)
    }

    func testAConversationStreamsIsKeptOnTheDeviceAndNewConversationClearsIt() async throws {
        let (store, transport, credentials, disk) = makeStore()
        var bodies: [[String: Any]] = []
        transport.sse = { request in
            bodies.append(try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]))
            return (200, [
                "event: text\ndata: {\"delta\":\"그럼 \"}\n\nevent: text\ndata: {\"delta\":\"해 볼까요?\"}\n\n",
                "event: tool\ndata: {\"name\":\"exercise\",\"input\":\(Self.exerciseJSON)}\n\n",
                "event: tool\ndata: {\"name\":\"choices\",\"input\":{\"options\":[\"좋아요\",\"다른 거\"]}}\n\n",
                "event: tool\ndata: {\"name\":\"hologram\",\"input\":{\"x\":1}}\n\n",
                "event: done\ndata: {\"remaining\":41,\"stop\":\"end_turn\"}\n\n",
            ])
        }
        store.send("  명암이 좀 부족해 ", to: "croquis-coach")
        await waitUntilIdle(store)
        var messages = store.messages("croquis-coach")
        XCTAssertEqual(messages.map(\.role), [.user, .assistant])
        XCTAssertEqual(messages[0].text, "명암이 좀 부족해")
        XCTAssertEqual(messages[1].text, "그럼 해 볼까요?")
        XCTAssertEqual(messages[1].tools.map(\.name), ["exercise", "choices", "hologram"], "An unknown tool stays in the history")
        XCTAssertEqual(store.remaining, 41)
        XCTAssertEqual((bodies[0]["messages"] as? [[String: Any]])?.count, 1)

        // Finishing the exercise asks the coach to react at once, with every tool's result in order.
        let answer = messages[1]
        store.finishExercise(.init(completed: true, seconds: 252, goal: 300), kind: .time, tool: answer.tools[0].id, in: answer.id, botID: "croquis-coach")
        await waitUntilIdle(store)
        messages = store.messages("croquis-coach")
        XCTAssertEqual(messages.map(\.role), [.user, .assistant, .user, .assistant])
        XCTAssertEqual(messages[2].text, ""); XCTAssertEqual(messages[2].results, ["completed", "shown", "shown"])
        XCTAssertEqual(messages[1].tools[0].result, "completed")
        XCTAssertEqual(messages[1].tools[0].outcome?.seconds, 252, "How it went stays on the card")
        let sent = try XCTUnwrap(bodies.last?["messages"] as? [[String: Any]])
        XCTAssertEqual(sent.last?["results"] as? [String], ["completed", "shown", "shown"])

        // A choice is that tool's result and the next message.
        let second = messages[3]
        let choices = try XCTUnwrap(second.tools.first { $0.name == "choices" })
        store.choose("다른 거", tool: choices.id, in: second.id, botID: "croquis-coach")
        await waitUntilIdle(store)
        messages = store.messages("croquis-coach")
        XCTAssertEqual(messages[4].text, "다른 거"); XCTAssertEqual(messages[4].results, ["shown", "다른 거", "shown"])

        // Kept on the device: another store over the same folder sees it.
        let reopened = ChatStore(client: store.client, credentials: credentials, disk: disk)
        // Dates go through seconds since 1970 and may differ in the last bits; everything else is the same.
        func undated(_ list: [ChatMessage]) -> [ChatMessage] { list.map { var m = $0; m.date = .distantPast; return m } }
        XCTAssertEqual(undated(reopened.messages("croquis-coach")), undated(messages))
        XCTAssertEqual(zip(reopened.messages("croquis-coach"), messages).map { abs($0.date.timeIntervalSince($1.date)) < 0.001 }, Array(repeating: true, count: messages.count))
        reopened.newConversation("croquis-coach")
        XCTAssertEqual(reopened.messages("croquis-coach"), [])
        XCTAssertEqual(ChatStore(client: store.client, credentials: credentials, disk: disk).messages("croquis-coach"), [], "Cleared on disk too")
    }

    func testAFailedAnswerKeepsTheQuestionForRetryAndARefusalIsMarked() async throws {
        let (store, transport, _, _) = makeStore()
        transport.sse = { _ in (502, [#"{"error":"upstream"}"#]) }
        store.send("hi", to: "croquis-coach")
        await waitUntilIdle(store)
        XCTAssertEqual(store.failure("croquis-coach"), .upstream)
        XCTAssertEqual(store.messages("croquis-coach").map(\.role), [.user], "No half answer is kept")
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"Sorry.\"}\n\nevent: tool\ndata: {\"name\":\"choices\",\"input\":{\"options\":[\"a\",\"b\"]}}\n\nevent: done\ndata: {\"remaining\":0,\"stop\":\"refusal\"}\n\n"]) }
        store.retry("croquis-coach")
        await waitUntilIdle(store)
        XCTAssertNil(store.failure("croquis-coach"))
        XCTAssertEqual(store.messages("croquis-coach").last?.refused, true)
        XCTAssertEqual(store.remaining, 0)
        transport.sse = { _ in (429, [#"{"error":"daily"}"#]) }
        store.send("again", to: "croquis-coach")
        await waitUntilIdle(store)
        XCTAssertEqual(store.failure("croquis-coach"), .daily)
        XCTAssertFalse(ChatError.daily.retryable)
    }

    func testAnExerciseLeftWithoutFinishingIsSentAsShown() async throws {
        let (store, transport, _, _) = makeStore()
        transport.sse = { _ in (200, ["event: tool\ndata: {\"name\":\"exercise\",\"input\":\(Self.exerciseJSON)}\n\nevent: done\ndata: {}\n\n"]) }
        store.send("hands", to: "croquis-coach")
        await waitUntilIdle(store)
        store.send("I looked but did not draw", to: "croquis-coach")
        await waitUntilIdle(store)
        XCTAssertEqual(store.messages("croquis-coach")[2].results, ["shown"])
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
        XCTAssertNil(ChatExercise(input(["a", "b", "c", "d"])), "At most three tags")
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
        transport.sse = { _ in (200, ["event: tool\ndata: {\"name\":\"exercise\",\"input\":\(Self.exerciseJSON)}\n\nevent: done\ndata: {}\n\n"]) }
        store.send("shading", to: "croquis-coach")
        await waitUntilIdle(store)
        let answer = store.messages("croquis-coach")[1]
        let exercise = try XCTUnwrap(ChatExercise(answer.tools[0].input))
        let run = try ChatExerciseRun(exercise: exercise, botID: "croquis-coach", messageID: answer.id, toolID: answer.tools[0].id)
        store.begin(run)
        XCTAssertFalse(run.paused, "Start starts the clock")
        run.togglePause(); XCTAssertTrue(run.paused)
        run.togglePause(); XCTAssertFalse(run.paused)
        // The user talks to the coach mid-exercise: the tool is answered as shown.
        transport.sse = { _ in (200, ["event: text\ndata: {\"delta\":\"Keep going\"}\n\nevent: done\ndata: {}\n\n"]) }
        store.send("is this right?", to: "croquis-coach")
        await waitUntilIdle(store)
        XCTAssertEqual(store.messages("croquis-coach")[2].results, ["shown"])
        XCTAssertTrue(store.run === run, "The exercise keeps running while the user talks")
        // Done later: the coach hears it as a note, since the tool was already answered.
        store.finishRun(completed: true)
        await waitUntilIdle(store)
        XCTAssertNil(store.run)
        let messages = store.messages("croquis-coach")
        XCTAssertEqual(messages[4].note, true)
        XCTAssertFalse(messages[4].text.isEmpty)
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
        XCTAssertEqual(store.start(of: bot)?.id, "rain", "The first start until one is chosen")
        store.setStart("night", botID: "cafe-haru")
        XCTAssertEqual(store.start(of: bot)?.id, "night")
        XCTAssertEqual(store.userName(for: bot), "Guest", "The bot's default name")
        store.setUserName(" Mina ", botID: "cafe-haru")
        XCTAssertEqual(store.userName(for: bot), "Mina")
        XCTAssertEqual(store.display("Hi {{user}}", bot: bot), "Hi Mina")
        var body: [String: Any] = [:]
        transport.sse = { request in
            body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            return (200, ["event: text\ndata: {\"delta\":\"*smiles*\"}\n\nevent: done\ndata: {}\n\n"])
        }
        store.send("hello", to: "cafe-haru")
        await waitUntilIdle(store)
        let messages = store.messages("cafe-haru")
        XCTAssertEqual(messages.map(\.role), [.assistant, .user, .assistant])
        XCTAssertEqual(messages[0].start, "night"); XCTAssertEqual(messages[0].text, "Late again, {{user}}?", "Kept as the settings wrote it")
        XCTAssertEqual(body["start"] as? String, "night")
        XCTAssertEqual(body["user"] as? String, "Mina")
        let sent = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(sent.first?["role"] as? String, "assistant")
        XCTAssertEqual(sent.first?["text"] as? String, "Late again, Mina?", "The opening message goes first, with the name filled in")
        // Choosing another start now changes nothing in this conversation, only the next one.
        store.setStart("rain", botID: "cafe-haru")
        XCTAssertEqual(store.start(of: bot)?.id, "night")
        store.newConversation("cafe-haru", start: "rain")
        XCTAssertEqual(store.start(of: bot)?.id, "rain")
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

    // MARK: Helpers

    static let exerciseJSON = #"{"title":"명암 3단계 크로키","instruction":"밝은 면, 중간, 그림자만 칠해 보세요.","tags":["solo","monochrome","chiaroscuro"],"goal":{"kind":"time","value":300}}"#
    static var exerciseInput: ChatJSON { try! JSONDecoder().decode(ChatJSON.self, from: Data(exerciseJSON.utf8)) }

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
            if store.sendingBot == nil { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The answer never finished", file: file, line: line)
    }

    private func assertThrows(_ expected: ChatError, _ message: String = "", file: StaticString = #filePath, line: UInt = #line, _ run: () async throws -> Void) async {
        do { try await run(); XCTFail("No error. \(message)", file: file, line: line) }
        catch { XCTAssertEqual(error as? ChatError, expected, message, file: file, line: line) }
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
