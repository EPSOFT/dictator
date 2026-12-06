import XCTest
@testable import HarnessCore

final class TelegramBotTopicRulesTests: XCTestCase {
    let owner = TelegramBotOwner(userId: 42, chatId: 42, name: "Owner", username: "owner", paired: Date())

    func inTopic(_ thread: Any) -> [String: Any] {
        return ["message_thread_id": thread, "is_topic_message": true]
    }

    func testAnOwnerMessageInADirectChatTopicCarriesTheTopic() {
        let now = Date()
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(1, text: "plan my trip", extra: inTopic(7)), owner: owner, now: now), .owner(text: "plan my trip", thread: 7))
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(2, text: "/start", extra: inTopic(7)), owner: owner, now: now), .ownerHello(thread: 7))
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(3, text: "/pair ABCDEFGH", extra: inTopic(7)), owner: owner, now: now), .ownerNotice(.alreadyPaired, thread: 7))
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(4, text: "old", date: now.addingTimeInterval(-TelegramBotInbox.staleAfter - 5), extra: inTopic(7)), owner: owner, now: now), .ownerNotice(.stale, thread: 7))
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(5, text: "/stop", extra: inTopic(7)), owner: owner, now: now), .ownerStop, "/stop stops the running answer from any topic")
        var photo = inTopic(7)
        photo["photo"] = [["file_id": "p1", "file_unique_id": "u1", "width": 10, "height": 10, "file_size": 100]]
        photo["caption"] = "what is this?"
        guard case let .ownerMedia(media) = TelegramBotInbox.classify(BotUpdates.message(6, text: nil, extra: photo), owner: owner, now: now) else {
            return XCTFail("a photo in a topic is the owner's media")
        }
        XCTAssertEqual(media.thread, 7)
        var forward = inTopic(7)
        forward["forward_origin"] = ["type": "user", "date": 1]
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(7, text: "read this", extra: forward), owner: owner, now: now), .ownerMedia(TelegramBotIncoming(caption: "read this", forwarded: true, thread: 7)))
    }

    func testOnlyARealTopicMessageLeavesTheMainHistory() {
        let now = Date()
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(1, text: "hi"), owner: owner, now: now), .owner(text: "hi"))
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(2, text: "hi", extra: ["message_thread_id": 7]), owner: owner, now: now), .owner(text: "hi"), "a thread id without is_topic_message isn't a topic")
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(3, text: "hi", extra: inTopic(0)), owner: owner, now: now), .owner(text: "hi"))
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(4, text: "hi", extra: inTopic(-3)), owner: owner, now: now), .owner(text: "hi"))
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(5, text: "hi", extra: inTopic("7")), owner: owner, now: now), .owner(text: "hi"))
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(6, text: "hi", extra: inTopic(TelegramBotRunner.topicLimit)), owner: owner, now: now), .owner(text: "hi"))
        XCTAssertEqual(TelegramBotInbox.classify(BotUpdates.message(7, from: 43, text: "hi", extra: inTopic(7)), owner: owner, now: now), .stranger(user: 43, chat: 43), "a stranger's topic changes nothing")
    }

    func testEachTopicHasItsOwnSessionAndTheMainTopicKeepsTodaysKey() {
        let key = TelegramBotRunner.topicChat(7)
        XCTAssertEqual(TelegramBotRunner.topicChat(nil), TelegramBotRunner.chat)
        XCTAssertEqual(TelegramBotRunner.topicChat(0), TelegramBotRunner.chat)
        XCTAssertEqual(TelegramBotRunner.sessionKey(TelegramBotRunner.chat), "telegram-chat--268268", "the existing direct chat history stays where it is")
        XCTAssertEqual(TelegramBotRunner.sessionKey(key), "telegram-chat--268268-topic-7")
        XCTAssertEqual(TelegramBotRunner.sessionKey("42"), "telegram-chat-42")
        XCTAssertEqual(TelegramBotRunner.sessionKey(TelegramBotRunner.groupChat(-100, thread: 7)), "telegram-chat-\(TelegramBotRunner.groupChat(-100, thread: 7))")
        XCTAssertNotEqual(TelegramBotRunner.topicChat(8), key)
        XCTAssertEqual(TelegramBotRunner.topicChat(7), key, "the same topic always finds its history")
        XCTAssertEqual(TelegramBotRunner.topic(of: key), 7)
        XCTAssertEqual(TelegramBotRunner.topic(of: TelegramBotRunner.topicChat(2_147_483_647)), 2_147_483_647)
        XCTAssertNil(TelegramBotRunner.topic(of: TelegramBotRunner.chat))
        XCTAssertNil(TelegramBotRunner.topic(of: TelegramBotRunner.groupChat(-100, thread: 7)))
        XCTAssertNil(TelegramBotRunner.topic(of: "-26829000000000000"))
        XCTAssertNil(TelegramBotRunner.topic(of: "1-26829000000000007"))
        for chat in [key, TelegramBotRunner.topicChat(8)] {
            XCTAssertEqual(ClientServer.chatId(chat), chat, "the key is a chat id the client server takes")
            XCTAssertEqual(chat.count, TelegramBotRunner.singleUseLength)
            XCTAssertTrue(TelegramBotRunner.isTopicChat(chat))
            XCTAssertTrue(TelegramBotRunner.isBotChat(chat), "deliveries from it go to the paired bot")
            XCTAssertTrue(TelegramBotRunner.isOwnerSession(chat), "its approvals are asked in the paired bot like the main topic's")
            XCTAssertFalse(TelegramBotRunner.isSingleUse(chat), "it is never swept as a single-use session")
            XCTAssertFalse(TelegramBotRunner.isGroupChat(chat))
            XCTAssertEqual(Automations.account(chat), TelegramBotRunner.chat, "lookups use the bot account")
            XCTAssertTrue(ActiveCaller(session: chat, chat: chat).ownsBotRequest(running: [chat]))
        }
        XCTAssertFalse(TelegramBotRunner.isTopicChat(TelegramBotRunner.singleUseChat()))
        XCTAssertNil(TelegramBotRunner.ownerChat(nil))
        XCTAssertEqual(TelegramBotRunner.ownerChat(7), key)
    }

    func testTopicSettingsAreReadFromTheBotAndSentAsOneCall() {
        XCTAssertNil(TelegramBotUser(json: FakeBotTransport.me)?.topics, "an older answer without the fields says nothing about topics")
        var me = FakeBotTransport.me
        me["has_topics_enabled"] = true
        me["allows_users_to_create_topics"] = false
        me["has_topic_sidebar"] = true
        XCTAssertEqual(TelegramBotUser(json: me)?.topics, TelegramBotTopics(enabled: true, usersCreate: false, sidebar: true))
        let parameters = TelegramBotTopics(enabled: false, usersCreate: true, sidebar: false).parameters
        XCTAssertEqual(parameters.count, 3, "no other bot setting changes")
        XCTAssertEqual(parameters["has_topics_enabled"] as? Bool, false)
        XCTAssertEqual(parameters["allows_users_to_create_topics"] as? Bool, true)
        XCTAssertEqual(parameters["has_topic_sidebar"] as? Bool, false)
    }
}

final class TelegramBotTopicRunnerTests: XCTestCase {
    let token = "123456789:AAEexampleexampleexampleexample_-x"
    var root: URL!
    var transport: FakeBotTransport!
    var secrets: MemoryBotSecrets!
    var runner: TelegramBotRunner!
    let replyMethods: Set<String> = ["sendMessage", "sendChatAction", "sendMessageDraft", "sendRichMessageDraft", "sendRichMessage"]

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("telegram-bot-topics-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        transport = FakeBotTransport()
        secrets = MemoryBotSecrets()
        secrets.storedToken = token
        runner = TelegramBotRunner(secrets: secrets, transport: transport, url: root.appendingPathComponent("telegram-bot.json"), journal: Journal(url: nil), backoff: TelegramBotBackoff(base: 0.05, cap: 0.2), pollTimeout: 1)
    }

    override func tearDown() {
        runner.shutdown()
        try? FileManager.default.removeItem(at: root)
    }

    func start(paired: Bool = true) {
        if paired {
            secrets.storedOwner = TelegramBotOwner(userId: 42, chatId: 42, name: "Owner", username: "owner", paired: Date())
        }
        runner.setEnabled(true)
        XCTAssertTrue(transport.wait { $0.contains { $0.method == "getUpdates" } })
    }

    func thread(_ call: FakeBotTransport.Call) -> Int64? {
        return call.parameters["message_thread_id"] as? Int64
    }

    func testAMessageInATopicRunsInThatTopicsSessionAndEverythingComesBackThere() throws {
        let started = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var chats: [String?] = []
        runner.ask = { request, _ in
            lock.lock()
            chats.append(request.chat)
            lock.unlock()
            started.signal()
            gate.wait()
            return .success("the answer for the topic")
        }
        start()
        transport.push(.success([BotUpdates.message(1, text: "plan my trip", extra: ["message_thread_id": 7, "is_topic_message": true])]))
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(transport.wait { $0.contains { $0.method == "sendChatAction" } }, "typing shows in the topic")
        runner.noteConfirmation("Send a message to Mom?")
        XCTAssertNotNil(runner.ask(TelegramBotAsk(kind: "send_message", title: "Send as you?", text: "hi", action: "Send")) { _ in true })
        XCTAssertTrue(transport.wait { $0.contains { $0.method == "sendMessage" && $0.parameters["reply_markup"] != nil } })
        gate.signal()
        XCTAssertTrue(transport.wait { $0.contains { ($0.parameters["text"] as? String) == "the answer for the topic" } })
        lock.lock()
        XCTAssertEqual(chats, [TelegramBotRunner.topicChat(7)])
        lock.unlock()
        let outgoing = transport.snapshot().filter { replyMethods.contains($0.method) }
        XCTAssertGreaterThanOrEqual(outgoing.count, 4)
        XCTAssertEqual(outgoing.filter { thread($0) != 7 }.map(\.method), [], "the typing, the confirmation note, the approval and the answer all go to topic 7")
        XCTAssertTrue(outgoing.allSatisfy { ($0.parameters["chat_id"] as? Int64) == 42 })
    }

    func testTheMainTopicKeepsItsSessionAndSendsWithoutAThread() {
        let lock = NSLock()
        var chats: [String?] = []
        runner.ask = { request, _ in
            lock.lock()
            chats.append(request.chat)
            lock.unlock()
            return .success("main answer")
        }
        start()
        transport.push(.success([BotUpdates.message(1, text: "hello")]))
        XCTAssertTrue(transport.wait { $0.contains { ($0.parameters["text"] as? String) == "main answer" } })
        lock.lock()
        XCTAssertEqual(chats, [nil], "the direct chat's history stays in today's session")
        lock.unlock()
        XCTAssertTrue(transport.snapshot().filter { replyMethods.contains($0.method) }.allSatisfy { $0.parameters["message_thread_id"] == nil })
    }

    func testNoticesAndTheGreetingAnswerInTheTopic() {
        runner.ask = { _, _ in .success("unused") }
        start()
        transport.push(.success([BotUpdates.message(1, text: "/start", extra: ["message_thread_id": 9, "is_topic_message": true]), BotUpdates.message(2, text: "old", date: Date().addingTimeInterval(-TelegramBotInbox.staleAfter - 5), extra: ["message_thread_id": 9, "is_topic_message": true])]))
        XCTAssertTrue(transport.wait { $0.filter { $0.method == "sendMessage" }.count == 2 })
        let sent = transport.snapshot().filter { $0.method == "sendMessage" }
        XCTAssertEqual(sent.first?.parameters["text"] as? String, TelegramBotRunner.helloReply)
        XCTAssertEqual(sent.last?.parameters["text"] as? String, TelegramBotRunner.text(for: .stale))
        XCTAssertEqual(sent.map(thread), [9, 9])
    }

    func testReportsAndFilesForATopicSessionGoBackToThatTopic() {
        start()
        runner.deliver("a background task finished", chat: TelegramBotRunner.topicChat(7))
        runner.deliver(params: ["chat": TelegramBotRunner.topicChat(7), "text": "chart", "file": ["name": "chart.png", "mime": "image/png", "data": Data([1, 2]).base64EncodedString()]])
        runner.deliver(params: ["chat": TelegramBotRunner.topicChat(7), "text": "a scheduled reminder"])
        runner.deliver("for the main topic", chat: TelegramBotRunner.chat)
        runner.deliver("from a group session", chat: TelegramBotRunner.groupChat(-100, thread: 3))
        XCTAssertTrue(transport.wait { calls in calls.contains { $0.method == "sendPhoto" } && calls.filter { $0.method == "sendMessage" }.count == 4 })
        let sent = transport.snapshot().filter { $0.method == "sendMessage" }
        let byText = Dictionary(sent.map { ($0.parameters["text"] as? String ?? "", thread($0)) }, uniquingKeysWith: { first, _ in first })
        XCTAssertEqual(byText["a background task finished"], .some(7))
        XCTAssertEqual(byText["a scheduled reminder"], .some(7))
        XCTAssertEqual(byText["for the main topic"], .some(nil))
        XCTAssertEqual(byText["from a group session"], .some(nil), "group sessions still report to the main topic")
        XCTAssertTrue(transport.forms.first?.form.fields.contains(TelegramBotForm.Field(name: "message_thread_id", value: "7")) == true)
    }

    func testADeletedTopicStillGetsTheAnswerInTheMainChat() {
        start()
        transport.script("sendMessage", .failure(.refused(code: 400, description: "Bad Request: message thread not found")))
        transport.script("sendPhoto", .failure(.refused(code: 400, description: "Bad Request: message thread not found")))
        runner.deliver("still delivered", chat: TelegramBotRunner.topicChat(7))
        runner.deliver(params: ["chat": TelegramBotRunner.topicChat(7), "text": "", "file": ["name": "chart.png", "mime": "image/png", "data": Data([1]).base64EncodedString()]])
        XCTAssertTrue(transport.wait { calls in calls.filter { $0.method == "sendMessage" }.count == 2 && calls.filter { $0.method == "sendPhoto" }.count == 2 })
        let sent = transport.snapshot().filter { $0.method == "sendMessage" }
        XCTAssertEqual(sent.map(thread), [7, nil])
        XCTAssertEqual(sent.last?.parameters["text"] as? String, "still delivered")
        XCTAssertEqual(transport.forms.map { $0.form.fields.contains { $0.name == "message_thread_id" } }, [true, false])
        XCTAssertFalse(TelegramBotAPIError.refused(code: 400, description: "Bad Request: chat not found").isMissingTopic, "other refusals don't move the answer")
    }

    func testTheSettingsSwitchCallsSetMySettingsAndShowsTelegramsError() {
        var me = FakeBotTransport.me
        me["has_topics_enabled"] = false
        me["allows_users_to_create_topics"] = true
        me["has_topic_sidebar"] = false
        transport.getMe = [.success(me)]
        XCTAssertNotNil(runner.setTopics(TelegramBotTopics(enabled: true)).failureMessage, "nothing is sent while the bot is off")
        XCTAssertFalse(transport.snapshot().contains { $0.method == "setMySettings" })
        start(paired: false)
        XCTAssertEqual(runner.status.topics, TelegramBotTopics(enabled: false, usersCreate: true, sidebar: false))
        XCTAssertNil(runner.setTopics(TelegramBotTopics(enabled: true, usersCreate: false, sidebar: true)).failureMessage)
        let calls = transport.snapshot().filter { $0.method == "setMySettings" }
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.parameters["has_topics_enabled"] as? Bool, true)
        XCTAssertEqual(calls.first?.parameters["allows_users_to_create_topics"] as? Bool, false)
        XCTAssertEqual(calls.first?.parameters["has_topic_sidebar"] as? Bool, true)
        XCTAssertEqual(runner.status.topics, TelegramBotTopics(enabled: true, usersCreate: false, sidebar: true))
        XCTAssertFalse(runner.status.topicsBusy)
        transport.script("setMySettings", .failure(.refused(code: 400, description: "Bad Request: not enough rights to change bot settings")))
        let failure = runner.setTopics(TelegramBotTopics(enabled: false))
        XCTAssertTrue(failure.failureMessage?.contains("not enough rights to change bot settings") == true, "the app shows Telegram's reason")
        XCTAssertEqual(runner.status.topics, TelegramBotTopics(enabled: true, usersCreate: false, sidebar: true), "a refused change leaves the switch as it was")
        XCTAssertFalse(runner.status.topicsBusy)
    }
}

final class TelegramBotTopicSessionTests: XCTestCase {
    func testEachTopicTalksToItsOwnAgentSession() throws {
        let hermes = FakeHermes()
        hermes.answer = { text, _ in "echo: \(text)" }
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let main = try link.message(chat: TelegramBotRunner.chat, text: "main").sessionId
        let topic = try link.message(chat: TelegramBotRunner.topicChat(7), text: "topic").sessionId
        let again = try link.message(chat: TelegramBotRunner.topicChat(7), text: "again").sessionId
        let other = try link.message(chat: TelegramBotRunner.topicChat(8), text: "other").sessionId
        XCTAssertEqual(topic, again, "a topic keeps its history between messages")
        XCTAssertEqual(Set([main, topic, other]).count, 3, "topics never share a history")
        let chats = hermes.requests.filter { $0.path == "/v1/chat/completions" }
        XCTAssertEqual(chats.map { $0.header("X-Hermes-Session-Key") }, ["telegram-chat--268268", "telegram-chat--268268-topic-7", "telegram-chat--268268-topic-7", "telegram-chat--268268-topic-8"])
        XCTAssertEqual(link.chat(forAgentSession: topic ?? ""), TelegramBotRunner.topicChat(7))
    }

    func testATopicMessageTakesTheBotsMessagePath() throws {
        let hermes = FakeHermes()
        hermes.answer = { text, _ in "echo: \(text)" }
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let server = ClientServer(socketURL: URL(fileURLWithPath: "/tmp/unused.sock"), hooks: ClientHooks(link: { link }), journal: Journal(url: nil))
        var request = TelegramBotRequest(text: "what's in this topic?")
        request.chat = TelegramBotRunner.ownerChat(7)
        let reader = TelegramBotTurn.Reader()
        let response = try server.localRequest(method: "POST", path: "/v1/message", json: TelegramBotTurn.request(request), timeout: 30) { _ = reader.feed($0) }
        let reply = try TelegramBotTurn.outcome(status: response.status, lines: TelegramBotTurn.lines(response.body.isEmpty ? reader.body : response.body)).get()
        XCTAssertTrue(reply.contains("what's in this topic?"))
        XCTAssertTrue(hermes.requests.contains { $0.header("X-Hermes-Session-Key") == "telegram-chat--268268-topic-7" })
    }
}
