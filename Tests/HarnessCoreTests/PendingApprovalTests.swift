import XCTest
@testable import HarnessCore

extension TelegramBotConfirmationTests {
    func longDesk(now: @escaping () -> Date = Date.init) -> TelegramBotConfirmDesk {
        return TelegramBotConfirmDesk(now: now) { ask, onAnswer, onUnposted in
            self.runner.ask(ask, timeout: ask.lifetime ?? TelegramBotConfirm.timeout, onAnswer: onAnswer, onUnposted: onUnposted)
        }
    }

    func longAsk(_ id: String, resume: Bool = false) -> [String: Any] {
        return ["id": id, "kind": "send_message", "title": "Send as you?", "text": "hello", "action": "Send", "lifetime": 12 * 60 * 60, "resume": resume]
    }

    func testALongLivedQuestionAnswersWaitingAndTheNextPollCollectsALateTap() throws {
        startTurn()
        let desk = longDesk()
        let started = Date()
        XCTAssertEqual(desk.confirm(longAsk("long-ask-0001"), timeout: 0.3).1["answer"] as? String, "waiting", "the app's request returns instead of blocking for hours")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertNotNil(question())
        XCTAssertFalse(edits().contains { $0.hasSuffix(TelegramBotConfirm.Outcome.expired.line) }, "the question stays open in the bot")
        XCTAssertEqual(desk.waitingCount, 1)

        XCTAssertEqual(desk.confirm(longAsk("long-ask-0001", resume: true), timeout: 0.3).1["answer"] as? String, "waiting", "a resumed poll attaches to the same question")
        XCTAssertEqual(transport.snapshot().filter { $0.method == "sendMessage" && $0.parameters["reply_markup"] != nil }.count, 1, "the bot is asked once")

        let yes = try XCTUnwrap(buttons(question()).first?["callback_data"] as? String)
        press(yes, message: try XCTUnwrap(questionId()))
        XCTAssertTrue(waitFor { self.lastEdit(endsWith: .approvedHere) })
        XCTAssertEqual(desk.confirm(longAsk("long-ask-0001", resume: true), timeout: 0.3).1["answer"] as? String, "approved", "the tap made while nobody polled is handed over")
        XCTAssertEqual(desk.waitingCount, 0)
        XCTAssertEqual(desk.confirm(longAsk("long-ask-0001", resume: true), timeout: 0.3).1["answer"] as? String, "approved", "the answer is settled once")
        XCTAssertEqual(desk.confirm(longAsk("long-ask-0001"), timeout: 0.3).0, 409, "a fresh request can't ask the same question again")
    }

    func testALongLivedQuestionExpiresOnlyAfterItsLifetime() {
        startTurn()
        let lock = NSLock()
        var moment = Date()
        let clock = { () -> Date in
            lock.lock()
            defer { lock.unlock() }
            return moment
        }
        let desk = longDesk(now: clock)
        XCTAssertEqual(desk.confirm(longAsk("long-ask-0002"), timeout: 0.2).1["answer"] as? String, "waiting")
        lock.lock()
        moment = moment.addingTimeInterval(11 * 60 * 60)
        lock.unlock()
        XCTAssertEqual(desk.confirm(longAsk("long-ask-0002", resume: true), timeout: 0.2).1["answer"] as? String, "waiting", "still open after eleven hours")
        lock.lock()
        moment = moment.addingTimeInterval(60 * 60 + 1)
        lock.unlock()
        XCTAssertEqual(desk.confirm(longAsk("long-ask-0002", resume: true), timeout: 0.2).1["answer"] as? String, "expired")
        XCTAssertTrue(waitFor { self.lastEdit(endsWith: .expired) })
    }

    func testAMacAnswerToAWaitingQuestionSettlesItForTheNextPoll() {
        startTurn()
        let desk = longDesk()
        XCTAssertEqual(desk.confirm(longAsk("long-ask-0003"), timeout: 0.2).1["answer"] as? String, "waiting")
        XCTAssertEqual(desk.resolve(["id": "long-ask-0003", "approved": true]).1["ok"] as? Bool, true)
        XCTAssertTrue(waitFor { self.lastEdit(endsWith: .approvedOnMac) })
        XCTAssertEqual(desk.waitingCount, 0)
        XCTAssertEqual(desk.confirm(longAsk("long-ask-0003", resume: true), timeout: 0.2).1["answer"] as? String, "mac")
    }

    func testAShortQuestionStillExpiresAfterTheShortWindow() {
        startTurn()
        let desk = longDesk()
        var ask = longAsk("short-ask-0001")
        ask.removeValue(forKey: "lifetime")
        XCTAssertEqual(desk.confirm(ask, timeout: 0.3).1["answer"] as? String, "expired")
        XCTAssertTrue(waitFor { self.lastEdit(endsWith: .expired) })
        XCTAssertEqual(desk.waitingCount, 0)
    }
}

final class PendingApprovalTests: XCTestCase {
    func testAPendingApprovalEndsTheToolCallWithoutBlockingTheTurn() throws {
        let broker = ActionBroker(journal: Journal(url: nil))
        let awaiting: [String: Any] = ["awaiting_approval": true, "request": "Install Лисёнок-почтальон?", "open_until": "2026-12-02T09:00:00Z", "note": "The user hasn't answered the confirmation card yet."]
        let app = FakeApp(broker: broker) { request in
            request.action == "addon_apply" ? .success(try! JSONSerialization.data(withJSONObject: awaiting)) : nil
        }
        defer { app.stop() }
        app.waitUntilConnected()
        let started = Date()
        let outcome = broker.call(action: "addon_apply", paramsJSON: Data(#"{"id":"assistant.fox","summary":"Mail fox"}"#.utf8), fromAgent: true)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        guard case let .success(body) = outcome else {
            return XCTFail("a pending approval is a result, not an error the agent would retry")
        }
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["awaiting_approval"] as? Bool, true)
        XCTAssertEqual(object["request"] as? String, "Install Лисёнок-почтальон?")
        XCTAssertGreaterThan(ActionBroker.actions["addon_apply"] ?? 0, 150, "Telegram's short wait (140 s) ends before the broker gives up")
        XCTAssertGreaterThan(ActionBroker.actions["send_message"] ?? 0, 150)
    }

    func testTheAgentIsToldThatAWaitingApprovalIsNormalAndNotToAskAgain() {
        let soul = GuestFiles.soul(config: .default)
        XCTAssertTrue(soul.contains(GuestFiles.pendingApprovalGuide))
        XCTAssertTrue(GuestFiles.pendingApprovalGuide.contains("awaiting_approval"))
        XCTAssertTrue(GuestFiles.pendingApprovalGuide.contains("12 hours"))
        XCTAssertTrue(GuestFiles.pendingApprovalGuide.contains("[Approval update:"))
        XCTAssertTrue(GuestFiles.pendingApprovalGuide.contains("don't ask again"))
    }

    func testATimedOutPromptIsNotTreatedAsARefusal() {
        for autoApprove in [true, false] {
            var config = HarnessConfig.default
            config.autoApprove = autoApprove
            let soul = GuestFiles.soul(config: config)
            XCTAssertTrue(soul.contains(GuestFiles.approvalTimeoutGuide))
            XCTAssertFalse(soul.contains("Stop on decline or timeout"))
        }
        XCTAssertTrue(GuestFiles.approvalTimeoutGuide.contains("not a refusal"))
        XCTAssertTrue(GuestFiles.approvalTimeoutGuide.contains("Stop when the user declines"))
        XCTAssertTrue(InjectionGuard.unanswered("terminal").contains("not a refusal"))
    }
}
