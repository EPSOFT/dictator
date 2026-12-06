import XCTest
@testable import HarnessCore

final class TelegramFastPathTests: XCTestCase {
    func testClearTelegramReadRequestsAreRecognized() {
        XCTAssertEqual(TelegramFastPath.intent("give me last 100 messages from Work"), .lastMessages(chat: "Work", count: 100))
        XCTAssertEqual(TelegramFastPath.intent("Last 100 messages in Work chat"), .lastMessages(chat: "Work chat", count: 100))
        XCTAssertEqual(TelegramFastPath.intent("show me the latest 30 messages in @durov"), .lastMessages(chat: "@durov", count: 30))
        XCTAssertEqual(TelegramFastPath.intent("last messages from \"Family\"?"), .lastMessages(chat: "Family", count: 20))
        XCTAssertEqual(TelegramFastPath.intent("Can you show me 50 last messages in Saved Messages"), .lastMessages(chat: "Saved Messages", count: 50))
        XCTAssertEqual(TelegramFastPath.intent("show the last message from Anna"), .lastMessages(chat: "Anna", count: 1))
        XCTAssertEqual(TelegramFastPath.intent("unread"), .unread)
        XCTAssertEqual(TelegramFastPath.intent("Show my unread chats"), .unread)
        XCTAssertEqual(TelegramFastPath.intent("what did I miss?"), .unread)
        XCTAssertEqual(TelegramFastPath.intent("how many unread messages do I have"), .unreadCount)
        XCTAssertEqual(TelegramFastPath.intent("list my chats"), .listChats)
        XCTAssertEqual(TelegramFastPath.intent("find \"invoice\" in Work"), .search(query: "invoice", chat: "Work"))
        XCTAssertEqual(TelegramFastPath.intent("search in Work for invoice"), .search(query: "invoice", chat: "Work"))
        XCTAssertEqual(TelegramFastPath.intent("search my messages for flight tickets"), .search(query: "flight tickets", chat: nil))
        XCTAssertEqual(TelegramFastPath.intent("search in Work for \"invoice and receipts\""), .search(query: "invoice and receipts", chat: "Work"))
        XCTAssertEqual(TelegramFastPath.intent("send me the last 5 messages from Work"), .lastMessages(chat: "Work", count: 5))
        XCTAssertEqual(TelegramFastPath.intent("show the last message from Saved Messages"), .lastMessages(chat: "Saved Messages", count: 1), "the chat's name doesn't make it plural")
        XCTAssertEqual(TelegramFastPath.intent("search my messages for flights from Berlin"), .search(query: "flights from Berlin", chat: nil))
    }

    func testChatNamesReachTheResolverWithTheirFullTitle() {
        for name in ["The Office", "Weekend group", "Group Therapy", "Tennis channel"] {
            XCTAssertEqual(TelegramFastPath.intent("last 5 messages in " + name), .lastMessages(chat: name, count: 5))
            XCTAssertEqual(TelegramFastPath.intent("search in " + name + " for maple"), .search(query: "maple", chat: name))
            XCTAssertEqual(TelegramFastPath.intent("last 5 messages in the group «" + name + "»"), .lastMessages(chat: name, count: 5))
        }
    }

    func testAnythingMoreThanAPlainReadGoesToTheAgent() {
        let agentWork = [
            "give me last 100 messages from Work and summarize them",
            "last 50 messages in Work, then reply to Anna",
            "summarize the last 100 messages in Work",
            "translate last 10 messages from Anna",
            "last 10 messages from Anna; answer the last one",
            "покажи последние 10 сообщений из Работа и перескажи",
            "what did I miss in Work while I was away and who needs an answer",
            "give me last 100 messages",
            "last 1000 messages in Work",
            "last 0 messages in Work",
            "find a time for a meeting",
            "search the web for flights",
            "search Work for invoice",
            "send Anna the last message",
            "delete the last 10 messages in Work",
            "/tool telegram/read_messages {\"chat\":\"Work\"}",
            "last messages in Work\nand more",
            "hello",
            "what's new",
            "chats are boring",
            "search in Work for invoice and forward it to Bob",
            "search in Work for invoice, then summarize",
            "search in Work for invoice please explain why it is late",
            "search in Work for anything about the deadline? Is it moved",
            "search messages for invoice in Work",
            "search messages about refund policy why is it late",
            "найди в сообщениях про счет почему не оплачен",
            "найди в сообщениях про счет в чате Работа",
            "search in Work for \"invoice\" and forward it to \"Bob\"",
            "search my messages for \"invoice\" and forward it to \"Bob\"",
            "open the last 3 messages in Work",
            "open the last message from Anna",
            "send the last 5 messages from Work to Bob",
            "last messages from me",
            "последние сообщения от меня",
            "last message in Work: is it about the deploy",
            "last 5 messages from 2024"
        ]
        for text in agentWork {
            XCTAssertNil(TelegramFastPath.intent(text), text)
        }
    }

    func testRepliesUseOnlyMarksTheAppRendersAndKeepMessageTextAsWritten() {
        let shown = TelegramFastPath.escape("**loud** __soft__ ~~old~~ ||secret|| [label](https://x.example) snake_case_name @john_doe $$x$$")
        for mark in ["**", "__", "~~", "||", "](", "$$"] {
            XCTAssertFalse(shown.contains(mark), "\(mark) in a message must not turn into formatting: \(shown)")
        }
        XCTAssertFalse(shown.contains("\\"), "the app has no backslash escapes, so none are added")
        XCTAssertTrue(shown.contains("snake_case_name") && shown.contains("@john_doe"))
        XCTAssertEqual(shown.replacingOccurrences(of: "\u{2060}", with: ""), "**loud** __soft__ ~~old~~ ||secret|| [label](https://x.example) snake_case_name @john_doe $$x$$", "the visible text is what was written")
        XCTAssertTrue(TelegramFastPath.footer.contains("__Read straight from Telegram"), "italics are __…__ in the app")
        XCTAssertEqual(TelegramFastPath.escape("see https://github.com/a/b/blob/main/pkg/__init__.py now"), "see `https://github.com/a/b/blob/main/pkg/__init__.py` now", "a link keeps every character, so tapping it opens the right page")
        XCTAssertFalse(TelegramFastPath.escape("```swift let a = 1").contains("``"), "an unclosed fence can't swallow the messages after it")
    }

    func testAChatIsTheOneAskedForWhenItsTitleMatchesTheWayTelegramMatchesNames() {
        for (title, asked) in [("Dev-Ops", "Dev Ops"), ("Mom’s Group", "Mom's"), ("Мама", "Mama"), ("Anna Petrova", "anna"), ("John", "+1 555 123 4567"), ("Saved Messages", "Saved Messages")] {
            XCTAssertTrue(TelegramFastPath.resembles(title, asked), "\(asked) → \(title)")
        }
        XCTAssertFalse(TelegramFastPath.resembles("Dmitry's Public Channel", "Dima"))
    }

    func testOnlyARealQuestionAtTheEndMakesTheAgentWaitForAnAnswer() {
        XCTAssertTrue(AgentLink.asksQuestion("Done.\nWant me to summarize them?"))
        XCTAssertTrue(AgentLink.asksQuestion("**Which one?**"))
        XCTAssertFalse(AgentLink.asksQuestion("Sent to [Anna](tg://user?id=1)."))
        XCTAssertFalse(AgentLink.asksQuestion("Results: https://example.com/search?q=1"))
        XCTAssertFalse(AgentLink.asksQuestion("Is it late? It's moved to Friday.\nAll set."))
    }

    func testMessageTimesAndDayFilteringUseTheRequestTimeZone() throws {
        let messages: [[String: Any]] = [
            ["id": 1, "date": "2026-03-10T21:59:00Z", "from": "Fixture", "text": "first"],
            ["id": 2, "date": "invalid", "from": "Fixture", "text": "undated"],
            ["id": 3, "date": "2026-03-10T22:01:00Z", "from": "Fixture", "text": "last"]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["chat": ["id": 1, "title": "Fixture"], "messages": messages])
        let call: TelegramFastPath.Call = { _, _ in .success(data) }
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 7200))
        let listing = TelegramFastPath.run(.lastMessages(chat: "Fixture", count: 3), call: call, timeZone: zone)
        guard case let .answered(list) = listing else { return XCTFail("Expected message list") }
        XCTAssertTrue(list.text.contains("""
        __Tue 10 Mar 2026__
        `23:59` **Fixture**: first
        **Fixture**: undated

        __Wed 11 Mar 2026__
        `00:01` **Fixture**: last
        """))

        let day = TelegramFastPath.run(.day(chat: "Fixture", date: "2026-03-11"), call: call, timeZone: zone)
        guard case let .answered(filtered) = day else { return XCTFail("Expected messages for the requested day") }
        XCTAssertEqual(filtered.actions, 1)
        XCTAssertTrue(filtered.text.contains("`00:01` **Fixture**: last"))
        XCTAssertFalse(filtered.text.contains("**Fixture**: first"))
        XCTAssertFalse(filtered.text.contains("**Fixture**: undated"))
    }

    func testAReadThatStopsEarlyDoesNotClaimItIsEverything() {
        var reads = 0
        let outcome = TelegramFastPath.run(.lastMessages(chat: "Work", count: 100), call: { _, params in
            reads += 1
            guard reads == 1 else {
                return .failure("timed out")
            }
            let messages: [[String: Any]] = (71 ... 100).map { ["id": $0, "from": "Anna", "text": "message \($0)"] }
            return .success(try! JSONSerialization.data(withJSONObject: ["chat": ["id": 7, "title": "Work"], "messages": messages]))
        })
        guard case let .answered(reply) = outcome else {
            return XCTFail("\(outcome)")
        }
        XCTAssertTrue(reply.text.contains("30 of the 100 asked"), reply.text)
        XCTAssertFalse(reply.text.contains("that's all there is"))
    }

    func testTheFastPathStepsAsideWhenTelegramPicksAnotherChatOrSearchFindsNothing() {
        let otherChat = TelegramFastPath.run(.lastMessages(chat: "Dima", count: 5), call: { _, _ in
            .success(try! JSONSerialization.data(withJSONObject: ["chat": ["id": 7, "title": "Dmitry's Public Channel"], "messages": [["id": 1, "text": "hi"]]]))
        })
        guard case .declined = otherChat else {
            return XCTFail("a chat whose title doesn't match the name goes to the agent: \(otherChat)")
        }
        let byUsername = TelegramFastPath.run(.lastMessages(chat: "@dima", count: 1), call: { _, _ in
            .success(try! JSONSerialization.data(withJSONObject: ["chat": ["id": 7, "title": "Dmitry", "username": "@dima"], "messages": [["id": 1, "text": "hi"]]]))
        })
        guard case .answered = byUsername else {
            return XCTFail("a username names the chat exactly: \(byUsername)")
        }
        let nothing = TelegramFastPath.run(.search(query: "invoice", chat: nil), call: { _, _ in
            .success(try! JSONSerialization.data(withJSONObject: ["results": []]))
        })
        guard case .declined = nothing else {
            return XCTFail("an empty search goes to the agent, which can try other words: \(nothing)")
        }
        let refused = TelegramFastPath.run(.unread, call: { _, _ in .failure("The user declined this request.") })
        guard case let .answered(reply) = refused else {
            return XCTFail("a declined confirmation is the answer; the agent would only ask again: \(refused)")
        }
        XCTAssertTrue(reply.text.contains("declined"))
    }

    func testExplicitIdAndUsernameMustMatchTheReturnedIdentity() {
        let data = Data(#"{"chat":{"id":"22","title":"Сосна","type":"group","username":"@pine"},"messages":[]}"#.utf8)
        let contact = Data(#"{"chat":{"id":"11","title":"Anna","type":"user"},"messages":[]}"#.utf8)
        let phone = TelegramFastPath.run(.lastMessages(chat: "+15551234", count: 1), call: { _, _ in .success(contact) })
        guard case .answered = phone else {
            return XCTFail("A phone number is a supported chat reference")
        }
        for reference in ["11", "@cocHa", "@me"] {
            guard case .declined = TelegramFastPath.run(.lastMessages(chat: reference, count: 1), call: { _, _ in .success(data) }) else {
                return XCTFail("Accepted a different chat for \(reference)")
            }
        }
    }

    func testLaterPagesStayInTheResolvedChatEvenWhenTitlesMatch() throws {
        func page(chatId: String, messageId: Int) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["chat": ["id": chatId, "title": "Weekend in Rome", "type": "group"], "messages": [["id": messageId]]])
        }
        let first = try page(chatId: "11", messageId: 2)
        let other = try page(chatId: "22", messageId: 1)
        var references: [String] = []
        let outcome = TelegramFastPath.run(.lastMessages(chat: "Weekend in Rome", count: 2), call: { _, params in
            references.append(params["chat"] as? String ?? "")
            return .success(references.count == 1 ? first : other)
        })
        XCTAssertEqual(references, ["Weekend in Rome", "11"])
        guard case .declined = outcome else {
            return XCTFail("Mixed two chats on successive pages")
        }
    }

    func testScopedSearchChecksEveryHitBeforeShowingIt() throws {
        func hit(_ title: String, _ id: String) -> [String: Any] {
            ["id": 8, "text": "invoice", "chat": ["id": id, "title": title, "type": "group"]]
        }
        let wanted = hit("Weekend in Rome", "11")
        for results in [[hit("Tennis group", "22")], [wanted, hit("Weekend in Rome", "22")]] {
            let data = try JSONSerialization.data(withJSONObject: ["results": results])
            for intent in [TelegramIntent.search(query: "invoice", chat: "Weekend in Rome"), .media(chat: "Weekend in Rome", type: "photo", count: 5)] {
                guard case .declined = TelegramFastPath.run(intent, call: { _, _ in .success(data) }) else {
                    return XCTFail("Showed search results from another chat")
                }
            }
        }
    }

    func testAShortReplyToTheAgentsQuestionGoesToTheAgent() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, calls) = fakeTelegram(messages: 10)
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link)
        defer { server.stop() }
        _ = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "Should I mark them read or unread?"])
        let named = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "last 5 messages in Work"])
        XCTAssertEqual((try JSONSerialization.jsonObject(with: named.body) as? [String: Any])?["direct"] as? Bool, true, "a request that names its chat is clear even after a question")
        let answer = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "unread"])
        let answered = try XCTUnwrap(JSONSerialization.jsonObject(with: answer.body) as? [String: Any])
        XCTAssertNil(answered["direct"], "after the agent asked a question, the user's one word answers it")
        XCTAssertTrue((answered["reply"] as? String ?? "").hasSuffix("unread"))
        XCTAssertFalse(calls().contains { $0["action"] as? String == "unread_chats" })
        let asked = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "unread"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: asked.body) as? [String: Any])
        XCTAssertEqual(body["direct"] as? Bool, true, "once the agent's last reply isn't a question, Telegram answers directly again")
    }

    func testAMessageInAnyLanguageNamingAChatIsReadAfterOneSmallModelCall() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, calls) = fakeTelegram(messages: 250)
        defer { app.stop() }
        let lock = NSLock()
        var routed: [String] = []
        let (server, path) = try server(broker: broker, link: link) { text in
            lock.withLock { routed.append(text) }
            if text.contains("später") {
                return #"{"action": "none"}"#
            }
            if text.contains("bitte") {
                return nil
            }
            return #"{"action": "messages", "chat": 1, "count": 40}"#
        }
        defer { server.stop() }
        func send(_ text: String) throws -> [String: Any] {
            let response = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": text])
            return try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        }
        let read = try send("zeig mir die letzten 40 Nachrichten aus Work")
        XCTAssertEqual(read["direct"] as? Bool, true)
        XCTAssertTrue((read["reply"] as? String ?? "").contains("the last 40 messages"))
        XCTAssertEqual(lock.withLock { routed }.count, 1, "one small model call")
        XCTAssertTrue(hermes.requests.filter { $0.path == "/v1/chat/completions" }.isEmpty, "and no agent turn")
        XCTAssertTrue(calls().contains { $0["action"] as? String == "list_chats" && ($0["params"] as? [String: Any])?["_account"] as? String == "438078" }, "chat names come from the chat's own account")

        let write = try send("schreib Work, dass ich später komme")
        XCTAssertNil(write["direct"], "anything but a read goes to the agent")
        XCTAssertEqual(hermes.requests.filter { $0.path == "/v1/chat/completions" }.count, 1)
        let failed = try send("letzte Nachrichten aus Work bitte")
        XCTAssertNil(failed["direct"], "no usable answer from the small model goes to the agent")
        _ = try send("hello there")
        _ = try send("give me last 100 messages from Work")
        XCTAssertEqual(lock.withLock { routed }.count, 3, "a message naming no chat, or one the patterns already read, never asks the small model")

        _ = try send("Which chat do you mean?")
        XCTAssertEqual(lock.withLock { routed }.last, "Which chat do you mean?", "a Telegram word is enough to ask the small model, even with no chat named")
        let afterQuestion = try send("zeig mir die letzten 40 Nachrichten aus Work")
        XCTAssertNil(afterQuestion["direct"], "right after the agent asked something, a message naming a chat may be the answer")
        XCTAssertEqual(lock.withLock { routed }.count, 4, "so it isn't sorted at all")

        let (off, offPath) = try self.server(broker: broker, link: link, fastPath: false) { _ in
            XCTFail("the switch turns the small model off too")
            return nil
        }
        defer { off.stop() }
        let answered = try UnixSocketClient.request(socket: offPath, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "zeig mir die letzten 40 Nachrichten aus Work"])
        XCTAssertNil((try JSONSerialization.jsonObject(with: answered.body) as? [String: Any])?["direct"])
    }

    func testFilteredReadsUseTelegramsOwnFilters() {
        let zone = TimeZone(identifier: "UTC")!
        func message(_ id: Int, _ date: String) -> [String: Any] {
            ["id": id, "date": date, "from": "Anna", "text": "message \(id)"]
        }
        let page = [message(7, "2026-03-10T09:00:00Z"), message(8, "2026-03-11T08:00:00Z"), message(9, "2026-03-11T18:00:00Z"), message(10, "2026-03-12T07:00:00Z")]
        var asked: [[String: Any]] = []
        let unread = TelegramFastPath.run(.unreadIn(chat: "Work"), call: { action, params in
            asked.append(params)
            return .success(try! JSONSerialization.data(withJSONObject: ["chat": ["id": 7, "title": "Work", "unread": 2], "messages": page]))
        }, timeZone: zone)
        guard case let .answered(reply) = unread else {
            return XCTFail("\(unread)")
        }
        XCTAssertTrue(reply.text.contains("2 unread") && reply.text.contains("message 9") && reply.text.contains("message 10") && !reply.text.contains("message 8"), reply.text)
        XCTAssertEqual(asked.count, 1, "unread that fits the first page needs one call")

        let none = TelegramFastPath.run(.unreadIn(chat: "Work"), call: { _, _ in
            .success(try! JSONSerialization.data(withJSONObject: ["chat": ["id": 7, "title": "Work"], "messages": page]))
        }, timeZone: zone)
        guard case let .answered(empty) = none else {
            return XCTFail("\(none)")
        }
        XCTAssertTrue(empty.text.contains("No unread"))

        var dayParams: [String: Any] = [:]
        let day = TelegramFastPath.run(.day(chat: "Work", date: "2026-03-11"), call: { _, params in
            if dayParams.isEmpty {
                dayParams = params
            }
            return .success(try! JSONSerialization.data(withJSONObject: ["chat": ["id": 7, "title": "Work"], "messages": Array(page.prefix(3))]))
        }, timeZone: zone)
        guard case let .answered(dayReply) = day else {
            return XCTFail("\(day)")
        }
        XCTAssertEqual(dayParams["date"] as? String, "2026-03-11", "Telegram jumps to the day")
        XCTAssertTrue(dayReply.text.contains("message 8") && dayReply.text.contains("message 9") && !dayReply.text.contains("message 7"), "only that day's messages: \(dayReply.text)")

        var searchParams: [String: Any] = [:]
        let links = TelegramFastPath.run(.media(chat: "Work", type: "link", count: 20), call: { _, params in
            searchParams = params
            return .success(try! JSONSerialization.data(withJSONObject: ["results": [message(4, "2026-03-11T08:00:00Z").merging(["chat": ["id": 7, "title": "Work"]]) { $1 }]]))
        }, timeZone: zone)
        guard case let .answered(linksReply) = links else {
            return XCTFail("\(links)")
        }
        XCTAssertEqual(searchParams["type"] as? String, "link")
        XCTAssertEqual(searchParams["query"] as? String, "")
        XCTAssertTrue(linksReply.text.contains("links") && linksReply.text.contains("message 4"))
        let nobody = TelegramFastPath.run(.sentBy(sender: "Ben Miller", chat: "Work", count: 20), call: { _, _ in .success(try! JSONSerialization.data(withJSONObject: ["results": []])) }, timeZone: zone)
        guard case .declined = nobody else {
            return XCTFail("nothing found goes to the agent: \(nobody)")
        }
    }

    func streamed(_ path: String, _ text: String) throws -> [[String: Any]] {
        let response = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": text, "stream": true])
        return String(decoding: response.body, as: UTF8.self).split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }

    func testTheAgentStartsWhileTheMessageIsSortedAndStopsWhenTelegramAnswers() throws {
        let hermes = FakeHermes()
        hermes.hang = true
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, calls) = fakeTelegram(messages: 250)
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link) { _ in
            Thread.sleep(forTimeInterval: 0.5)
            return #"{"action": "messages", "chat": 1, "count": 40}"#
        }
        defer { server.stop() }
        let started = Date()
        let lines = try streamed(path, "zeig mir die letzten 40 Nachrichten aus Work")
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "the answer doesn't wait for the agent")
        let last = try XCTUnwrap(lines.last)
        XCTAssertEqual(last["direct"] as? Bool, true)
        XCTAssertTrue((last["reply"] as? String ?? "").contains("the last 40 messages"))
        XCTAssertFalse(lines.contains { $0["progress"] != nil }, "the agent's own progress never reached the chat")
        XCTAssertFalse(hermes.requests.filter { $0.path == "/v1/chat/completions" }.isEmpty, "the agent had started")
        XCTAssertFalse(link.isBusy(chat: "438078-19"), "and was stopped")
        XCTAssertTrue(calls().filter { $0["action"] as? String == "read_messages" }.allSatisfy { ($0["params"] as? [String: Any])?["_quiet"] as? Bool == true }, "a read beside the agent asks Telegram not to show a confirmation; the agent's own read would ask")
    }

    func testAMessageForTheAgentDoesntWaitForTheSortingCall() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, _) = fakeTelegram(messages: 10)
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link) { _ in
            Thread.sleep(forTimeInterval: 0.3)
            return #"{"action": "none"}"#
        }
        defer { server.stop() }
        let lines = try streamed(path, "schreib Work, dass ich später komme")
        let last = try XCTUnwrap(lines.last)
        XCTAssertNil(last["direct"])
        XCTAssertEqual(last["reply"] as? String, "echo: schreib Work, dass ich später komme")
        XCTAssertTrue(lines.contains { $0["delta"] != nil }, "the agent's text streamed once the message was sorted")

        let (slow, slowPath) = try self.server(broker: broker, link: link) { _ in
            Thread.sleep(forTimeInterval: 2)
            return #"{"action": "messages", "chat": 1, "count": 5}"#
        }
        defer { slow.stop() }
        let started = Date()
        let raced = try streamed(slowPath, "zeig mir die letzten 5 Nachrichten aus Work")
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.5, "an agent that answers first isn't held for the sorting call")
        XCTAssertNil(raced.last?["direct"])
        XCTAssertEqual(raced.last?["reply"] as? String, "echo: zeig mir die letzten 5 Nachrichten aus Work")
    }

    func testWithAMailInboxConnectedABareUnreadGoesToTheAgent() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, calls) = fakeTelegram(messages: 10)
        defer { app.stop() }
        let integrations = Integrations(url: nil, journal: Journal(url: nil))
        integrations.markInstalled("gmail", true)
        var hooks = ClientHooks(link: { link }, status: { [:] })
        hooks.telegramFastPath = { true }
        let path = NSTemporaryDirectory() + "fp-\(UUID().uuidString.prefix(8)).sock"
        let server = ClientServer(socketURL: URL(fileURLWithPath: path), hooks: hooks, journal: Journal(url: nil), broker: broker, integrations: integrations)
        try server.start()
        defer { server.stop() }
        let ambiguous = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "what's unread"])
        XCTAssertNil((try JSONSerialization.jsonObject(with: ambiguous.body) as? [String: Any])?["direct"], "with Gmail connected, unread could mean mail, so the agent answers")
        XCTAssertFalse(calls().contains { $0["action"] as? String == "unread_chats" })
        let named = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "last 5 messages in Work"])
        XCTAssertEqual((try JSONSerialization.jsonObject(with: named.body) as? [String: Any])?["direct"] as? Bool, true, "a read that names a chat is still answered from Telegram")
    }

    func testTheModelConnectionIsWarmedOnceTelegramAndTheAgentAreUp() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, _) = fakeTelegram(messages: 10)
        defer { app.stop() }
        let (server, _) = try server(broker: broker, link: link)
        defer { server.stop() }
        let lock = NSLock()
        var agentUp = false
        let warmed = DispatchSemaphore(value: 0)
        server.warmWhenTelegramConnects(ready: { lock.withLock { agentUp } }, warm: { warmed.signal() }, poll: 0.05)
        XCTAssertEqual(warmed.wait(timeout: .now() + 0.4), .timedOut, "Telegram alone isn't enough: the agent may still be booting")
        lock.withLock { agentUp = true }
        XCTAssertEqual(warmed.wait(timeout: .now() + 3), .success, "warmed as soon as both are up, so the first message doesn't open a connection")
    }

    func testAMessageSentWhileAnotherIsBeingSortedWaitsForIt() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, _) = fakeTelegram(messages: 10)
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link) { _ in
            Thread.sleep(forTimeInterval: 0.8)
            return #"{"action": "none"}"#
        }
        defer { server.stop() }
        let first = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = try? UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "schreib Work, dass ich später komme"])
            first.signal()
        }
        Thread.sleep(forTimeInterval: 0.3)
        let started = Date()
        _ = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "hello there"])
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.4, "the second message waited until the first was sorted, so it can't overtake it")
        XCTAssertEqual(first.wait(timeout: .now() + 5), .success)
    }

    func testTheDryRunShowsTheDecisionWithoutReadingAnything() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, calls) = fakeTelegram(messages: 10)
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link) { _ in #"{"action": "messages", "chat": 2, "count": 5}"# }
        defer { server.stop() }
        let response = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/telegram-route", json: ["text": "letzte 5 Nachrichten von Ben", "chats": ["Work", "Ben Miller", "Anna Petrova"]])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        XCTAssertEqual(body["chats"] as? [String], ["Ben Miller"], "only the chats the message names are shown to the model")
        XCTAssertNil(body["intent"] as? [String: Any], "the model pointed at a chat outside that list, so it isn't trusted")
        let none = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/telegram-route", json: ["text": "hello there", "chats": ["Work"]])
        XCTAssertEqual((try JSONSerialization.jsonObject(with: none.body) as? [String: Any])?["reason"] as? String, "names none of the chats and no Telegram words")
        XCTAssertTrue(calls().filter { $0["action"] as? String == "read_messages" }.isEmpty, "a dry run reads nothing")
    }

    private func fakeTelegram(messages total: Int, cap: Int = 30, failing: String? = nil) -> (ActionBroker, FakeApp, () -> [[String: Any]]) {
        let broker = ActionBroker(journal: Journal(url: nil))
        let lock = NSLock()
        var calls: [[String: Any]] = []
        let app = FakeApp(broker: broker) { request in
            let params = request.json["params"] as? [String: Any] ?? [:]
            lock.lock()
            calls.append(["action": request.action, "params": params])
            lock.unlock()
            if let failing {
                return .failure(failing)
            }
            switch request.action {
            case "read_messages":
                let limit = min((params["limit"] as? NSNumber)?.intValue ?? 20, cap)
                let before = (params["before"] as? NSNumber)?.intValue ?? total + 1
                let ids = Array(max(1, before - limit) ..< before)
                let base = Date(timeIntervalSince1970: 1_790_000_000)
                let messages: [[String: Any]] = ids.map { id in
                    ["id": id, "date": ISO8601DateFormatter().string(from: base.addingTimeInterval(Double(id) * 60)), "from": id % 2 == 0 ? "Anna" : "Ben", "outgoing": id % 5 == 0, "text": "message \(id)"]
                }
                return .success(try! JSONSerialization.data(withJSONObject: ["chat": ["id": 7, "title": "Work", "type": "group"], "messages": messages, "note": ""]))
            case "list_chats":
                return .success(try! JSONSerialization.data(withJSONObject: [["id": 7, "title": "Work", "type": "group"]]))
            case "list_contacts":
                return .success(try! JSONSerialization.data(withJSONObject: ["contacts": [["id": 8, "title": "Anna Petrova", "type": "user"]], "total": 1]))
            case "unread_chats":
                return .success(try! JSONSerialization.data(withJSONObject: ["chats": [["id": 7, "title": "Work", "unread": 2, "messages": [["id": 9, "date": "2026-11-08T10:00:00Z", "from": "Anna", "outgoing": false, "text": "lunch?"]]]], "note": ""]))
            default:
                return .failure("unknown action")
            }
        }
        app.waitUntilConnected()
        return (broker, app, { lock.lock(); defer { lock.unlock() }; return calls })
    }

    private func server(broker: ActionBroker, link: AgentLink, fastPath: Bool = true, route: ((String) -> String?)? = nil, posted: ((String, String) -> Void)? = nil) throws -> (ClientServer, String) {
        var hooks = ClientHooks(link: { link }, status: { [:] })
        hooks.telegramFastPath = { fastPath }
        if let posted {
            hooks.postReply = posted
        }
        if let route {
            hooks.telegramRoute = { _, _, text, _, _ in (route(text), "test model") }
        }
        let path = NSTemporaryDirectory() + "fp-\(UUID().uuidString.prefix(8)).sock"
        let server = ClientServer(socketURL: URL(fileURLWithPath: path), hooks: hooks, journal: Journal(url: nil), broker: broker)
        try server.start()
        return (server, path)
    }

    func testTheLast100MessagesComeStraightFromTelegramWithoutTheModel() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, calls) = fakeTelegram(messages: 250)
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link)
        defer { server.stop() }
        let started = Date()
        let response = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "give me last 100 messages from Work"])
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(response.status, 200)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        let reply = try XCTUnwrap(body["reply"] as? String)
        XCTAssertEqual(body["direct"] as? Bool, true)
        XCTAssertTrue(reply.contains("the last 100 messages"), reply)
        XCTAssertEqual(reply.components(separatedBy: "message ").count - 1, 100, "Telegram gives at most 30 per read; Dictator pages to the 100 asked for")
        XCTAssertTrue(reply.contains("message 151") && reply.contains("message 250") && !reply.contains("message 150:"))
        XCTAssertLessThan(reply.range(of: "message 151")!.lowerBound, reply.range(of: "message 250")!.lowerBound, "oldest first, like the chat")
        XCTAssertTrue(reply.contains("Read straight from Telegram"))
        let reads = calls().filter { $0["action"] as? String == "read_messages" }
        XCTAssertEqual(reads.count, 4)
        XCTAssertEqual((reads.first?["params"] as? [String: Any])?["_account"] as? String, "438078", "it reads from the account the chat belongs to")
        XCTAssertTrue(hermes.requests.filter { $0.path == "/v1/chat/completions" }.isEmpty, "no model call")
        XCTAssertLessThan(elapsed, 2, "measured: \(Int(elapsed * 1000)) ms")
        print("TELEGRAM-FAST-PATH last 100 messages: \(Int(elapsed * 1000)) ms, \(reads.count) Telegram reads, 0 model calls")

        _ = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "who wrote the most there?"])
        let next = try XCTUnwrap(hermes.requests.last { $0.path == "/v1/chat/completions" })
        XCTAssertTrue(String(decoding: next.body, as: UTF8.self).contains("showed them 100 messages"), "the agent learns what the user was shown, so a follow-up has context")
    }

    func testTemporaryDirectReadsLeaveTheSavedPhrasebookUntouched() throws {
        let hermes = FakeHermes()
        hermes.hang = true
        let link = AgentLink(apiKey: "", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, _) = fakeTelegram(messages: 20)
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link, route: { _ in
            #"{"action": "messages", "chat": 1, "count": 10}"#
        })
        defer { server.stop() }
        for stream in [false, true] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            server.phrasebook = TelegramPhrasebook(url: file)

            func read(temporary: Bool) throws {
                let response = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: [
                    "chat": temporary ? "1-1-1" : "1-1", "text": "покажи последние 10 сообщений из Work", "temporary": temporary, "stream": stream
                ])
                let final = try XCTUnwrap(response.body.split(separator: 10).last)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(final)) as? [String: Any])
                XCTAssertEqual(body["direct"] as? Bool, true)
            }

            try read(temporary: true)
            XCTAssertTrue(TelegramPhrasebook(url: file).phrases.isEmpty)
            try read(temporary: false)
            let saved = try XCTUnwrap(TelegramPhrasebook(url: file).phrases.first)
            try read(temporary: true)
            XCTAssertEqual(TelegramPhrasebook(url: file).phrases, [saved])
        }
    }

    func testARequestTheRouterSortedOnceIsAnsweredWithoutAModelNextTime() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, calls) = fakeTelegram(messages: 250)
        defer { app.stop() }
        let lock = NSLock()
        var routed: [String] = []
        let (server, path) = try server(broker: broker, link: link) { text in
            lock.withLock { routed.append(text) }
            return #"{"action": "messages", "chat": 1, "count": 40}"#
        }
        defer { server.stop() }
        server.phrasebook = TelegramPhrasebook(url: nil)
        func send(_ text: String) throws -> [String: Any] {
            let response = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": text])
            return try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        }
        let first = try send("покажи последние 40 сообщений из Work")
        XCTAssertEqual(first["direct"] as? Bool, true)
        XCTAssertEqual(lock.withLock { routed }.count, 1, "the first time, one small model call")
        let started = Date()
        let second = try send("покажи последние 15 сообщений из Work")
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(second["direct"] as? Bool, true)
        XCTAssertTrue((second["reply"] as? String ?? "").contains("the last 15 messages"), second["reply"] as? String ?? "")
        XCTAssertEqual(lock.withLock { routed }.count, 1, "the same request with another count needs no model")
        XCTAssertTrue(hermes.requests.filter { $0.path == "/v1/chat/completions" }.isEmpty, "and no agent turn")
        XCTAssertEqual(calls().filter { $0["action"] as? String == "read_messages" }.count, 3)
        print("PHRASEBOOK learned Russian request answered in \(Int(elapsed * 1000)) ms with 0 model calls")
    }

    func testAnUnreadQuestionInAnotherLanguageIsAnsweredInstantlyExceptInAGoalChat() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, _) = fakeTelegram(messages: 10)
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link)
        defer { server.stop() }
        server.phrasebook = PhrasebookFixture.phrasebook(["de"])
        let started = Date()
        let response = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "ungelesene Nachrichten"])
        let elapsed = Date().timeIntervalSince(started)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        XCTAssertEqual(body["direct"] as? Bool, true)
        XCTAssertTrue((body["reply"] as? String ?? "").contains("lunch?"))
        XCTAssertTrue(hermes.requests.filter { $0.path == "/v1/chat/completions" }.isEmpty, "no model call")
        XCTAssertLessThan(elapsed, 1, "measured: \(Int(elapsed * 1000)) ms")
        let goals = ChatGoals(url: nil, journal: Journal(url: nil))
        _ = goals.set(chat: "438078-20", key: "438078-20", agent: nil, condition: "the inbox is empty", turns: 5, seconds: 3600)
        server.goals = goals
        let inGoal = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-20", "text": "ungelesene Nachrichten"])
        let goalBody = try XCTUnwrap(JSONSerialization.jsonObject(with: inGoal.body) as? [String: Any])
        XCTAssertNil(goalBody["direct"], "a chat working toward a goal keeps every message for the agent")
        XCTAssertFalse(hermes.requests.filter { $0.path == "/v1/chat/completions" }.isEmpty)
    }

    func testADirectAnswerTelegramLeftBeforeGoesToTheChat() throws {
        signal(SIGPIPE, SIG_IGN)
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, _) = fakeTelegram(messages: 10)
        defer { app.stop() }
        let lock = NSLock()
        var posted: [(chat: String, text: String)] = []
        let (server, path) = try server(broker: broker, link: link, posted: { chat, text in
            lock.lock()
            posted.append((chat, text))
            lock.unlock()
        })
        defer { server.stop() }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: path.utf8)
            raw[path.utf8.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(connected, 0)
        let body = try JSONSerialization.data(withJSONObject: ["chat": "438078-19", "text": "what did I miss?", "stream": true])
        let request = Data("POST /v1/message HTTP/1.1\r\nHost: agent-harness\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body
        _ = request.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        let deadline = Date().addingTimeInterval(3)
        var count = 0
        while Date() < deadline {
            lock.lock()
            count = posted.count
            lock.unlock()
            if count > 0 {
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        lock.lock()
        defer { lock.unlock() }
        XCTAssertEqual(posted.first?.chat, "438078-19", "the reply Telegram left before is posted to the chat")
        XCTAssertTrue(posted.first?.text.contains("lunch?") == true)
    }

    func testUnreadIsAnsweredDirectlyAndStreamsAsAReply() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, _) = fakeTelegram(messages: 10)
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link)
        defer { server.stop() }
        let paged = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "last 60 messages in Work", "stream": true])
        let pagedLines = String(decoding: paged.body, as: UTF8.self).split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        XCTAssertEqual(pagedLines.last?["direct"] as? Bool, true)
        XCTAssertNotNil(pagedLines.first?["progress"], "a long read shows its progress first")
        XCTAssertTrue((pagedLines.last?["reply"] as? String ?? "").contains("that's all there is"), "a chat with fewer messages than asked says so")
        let response = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "what did I miss?", "stream": true])
        let lines = String(decoding: response.body, as: UTF8.self).split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let reply = try XCTUnwrap(lines.last?["reply"] as? String)
        XCTAssertTrue(reply.contains("Work") && reply.contains("lunch?"), reply)
        XCTAssertEqual(lines.last?["direct"] as? Bool, true)
        XCTAssertTrue(hermes.requests.filter { $0.path == "/v1/chat/completions" }.isEmpty)
    }

    func testAChatTelegramCantFindGoesToTheAgentAndTheSwitchTurnsItOff() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        let (broker, app, _) = fakeTelegram(messages: 10, failing: "no chat called Nowhere")
        defer { app.stop() }
        let (server, path) = try server(broker: broker, link: link)
        defer { server.stop() }
        let response = try UnixSocketClient.request(socket: path, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "last 5 messages in Nowhere"])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: response.body) as? [String: String], ["reply": "echo: last 5 messages in Nowhere"], "the agent takes it from there")

        let (working, workingApp, calls) = fakeTelegram(messages: 10)
        defer { workingApp.stop() }
        let (off, offPath) = try self.server(broker: working, link: link, fastPath: false)
        defer { off.stop() }
        let answered = try UnixSocketClient.request(socket: offPath, method: "POST", path: "/v1/message", json: ["chat": "438078-19", "text": "last 5 messages in Work"])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: answered.body) as? [String: String], ["reply": "echo: last 5 messages in Work"], "with the switch off everything goes to the agent, as before")
        XCTAssertTrue(calls().isEmpty)
    }
}
