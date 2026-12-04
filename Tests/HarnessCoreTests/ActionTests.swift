import XCTest
import LoomWidgetKit
@testable import HarnessCore

final class FakeApp {
    let broker: ActionBroker
    private var running = true
    private let lock = NSLock()
    var handled: [String] = []

    init(broker: ActionBroker, respond: @escaping (ActionRequest) -> ActionOutcome?) {
        self.broker = broker
        Thread.detachNewThread { [self] in
            while isRunning {
                guard let request = broker.next(wait: 0.2) else { continue }
                lock.lock()
                handled.append(request.action)
                lock.unlock()
                if let outcome = respond(request) {
                    _ = broker.complete(id: request.id, result: outcome)
                }
            }
        }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
    }

    func waitUntilConnected() {
        let deadline = Date().addingTimeInterval(5)
        while !broker.isAppConnected && Date() < deadline {
            usleep(10_000)
        }
    }
}

final class ActionBrokerTests: XCTestCase {

    func testOnlyAConnectedOlderTelegramTurnsChatLinksOff() {
        let broker = ActionBroker(journal: Journal(url: nil))
        XCTAssertFalse(broker.appLacksChatLinks, "with no Telegram connected nothing is known, so links stay on")
        XCTAssertNil(broker.next(wait: 0, peer: 7, features: [ActionBroker.agentMessagesFeature]))
        XCTAssertTrue(broker.appLacksChatLinks)
        XCTAssertNil(broker.next(wait: 0, peer: 7, features: [ActionBroker.agentMessagesFeature, ActionBroker.chatLinksFeature]))
        XCTAssertFalse(broker.appLacksChatLinks)
        XCTAssertEqual(ActionBroker.features(query: "wait=20&features=agent_messages,chat_links"), [ActionBroker.agentMessagesFeature, ActionBroker.chatLinksFeature])
    }

    func testTheNoteForAnOlderTelegramComesBeforeTheMessageAndTheSoulTeachesTheLinks() {
        XCTAssertEqual(AgentLink.noted("hello", plainChatNames: false), "hello")
        XCTAssertEqual(AgentLink.noted("hello", plainChatNames: true), AgentLink.plainChatNamesNote + "\n\nhello")
        let soul = GuestFiles.soul(config: .default)
        XCTAssertTrue(soul.contains("[Title](tg://chat?id=<chat id>)"))
        XCTAssertTrue(soul.contains("&message=<message id>"))
        XCTAssertTrue(soul.contains("[Name](tg://user?id=<id>)"))
    }

    func testATimerTelegramTookButAnsweredLateIsNotPostedAgain() {
        let broker = ActionBroker(journal: Journal(url: nil))
        let app = FakeApp(broker: broker) { _ in nil }
        app.waitUntilConnected()
        defer { app.stop() }
        XCTAssertTrue(ChatTimers.telegram(broker, timeout: 0.2)(["chat": "1-9", "text": "tea is ready"]), "Telegram took it, so ringing again would post it twice")
    }

    func testADeliveryTelegramTookIsReportedAsTakenNotTimedOut() {
        let broker = ActionBroker(journal: Journal(url: nil))
        let app = FakeApp(broker: broker) { _ in nil }
        app.waitUntilConnected()
        XCTAssertEqual(broker.notifyOnce(event: "assistant_message", params: [:], timeout: 0.2), .failure(ActionBrokerError.unconfirmed.description))
        XCTAssertEqual(broker.notify(event: "assistant_message", params: [:], timeout: 0.2), .failure(ActionBrokerError.timedOut.description), "other actions keep their timeout")
        app.stop()
        Thread.sleep(forTimeInterval: 0.3)
        let idle = ActionBroker(journal: Journal(url: nil))
        _ = idle.next(wait: 0)
        XCTAssertTrue(idle.isAppConnected)
        XCTAssertEqual(idle.notifyOnce(event: "assistant_message", params: [:], timeout: 0.2), .failure(ActionBrokerError.timedOut.description), "a message Telegram never took can be sent again")
        let crashing = ActionBroker(journal: Journal(url: nil), connectionGrace: 0.6, reconnectWait: 0)
        let taker = Thread {
            _ = crashing.next(wait: 5)
        }
        taker.start()
        _ = crashing.next(wait: 0)
        XCTAssertEqual(crashing.notifyOnce(event: "assistant_message", params: [:], timeout: 0.2), .failure(ActionBrokerError.appStopped.description), "Telegram took it and never polled again: it quit or crashed, most likely before posting, so the outbox sends it again after a reconnect; the delivery timeout (30 s) is shorter than the connection grace (40 s), so the deadline alone can't tell")
    }

    func testAnActionTheConnectedTelegramDoesNotOfferIsRefusedPlainly() {
        let broker = ActionBroker(journal: Journal(url: nil), reconnectWait: 0)
        XCTAssertNil(broker.appTools)
        XCTAssertFalse(broker.lacksInApp("loom_write_screen"))
        broker.reportAppTools(["unread_count", "loom_read_screen"])
        XCTAssertTrue(broker.lacksInApp("loom_write_screen"))
        XCTAssertFalse(broker.lacksInApp("unread_count"))
        XCTAssertFalse(broker.lacksInApp("snapshot"))
        XCTAssertEqual(broker.call(action: "loom_write_screen", paramsJSON: Data("{}".utf8)), .failure(ActionBroker.missingInApp("loom_write_screen")))
        XCTAssertEqual(broker.call(action: "unread_count", paramsJSON: Data("{}".utf8)), .failure(ActionBrokerError.appNotConnected.description))
    }

    func testFailsFastWhenAppIsNotConnected() {
        let broker = ActionBroker(journal: Journal(url: nil))
        XCTAssertFalse(broker.isAppConnected)
        XCTAssertEqual(broker.call(action: "unread_count", paramsJSON: Data("{}".utf8)), .failure(ActionBrokerError.appNotConnected.description))
    }

    func testWaitsForTelegramToReconnectAfterABriefDrop() throws {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 0.2, reconnectWait: 5)
        _ = broker.next(wait: 0)
        usleep(300_000)
        XCTAssertFalse(broker.isAppConnected)
        var outcome: ActionOutcome?
        let done = expectation(description: "call")
        DispatchQueue.global().async {
            outcome = broker.call(action: "unread_count", paramsJSON: Data("{}".utf8))
            done.fulfill()
        }
        usleep(300_000)
        let request = try XCTUnwrap(broker.next(wait: 5))
        XCTAssertTrue(broker.complete(id: request.id, result: .success(Data("{}".utf8))))
        wait(for: [done], timeout: 5)
        XCTAssertEqual(outcome, .success(Data("{}".utf8)))
    }

    func testAPollLeftOverFromAStoppedVMNeverTakesTheNextJob() throws {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 5, reconnectWait: 5, timeouts: [:])
        let staleReturned = expectation(description: "stale poll")
        var stale: ActionRequest?
        DispatchQueue.global().async {
            stale = broker.next(wait: 10)
            staleReturned.fulfill()
        }
        usleep(200_000)
        var inFlight: ActionOutcome?
        let inFlightDone = expectation(description: "in flight")
        DispatchQueue.global().async {
            inFlight = broker.notify(event: "vm_exec", params: ["command": "sleep 1"], timeout: 30)
            inFlightDone.fulfill()
        }
        wait(for: [staleReturned], timeout: 5)
        let taken = try XCTUnwrap(stale)
        XCTAssertEqual(taken.action, "vm_exec")

        let lingering = expectation(description: "lingering poll")
        var lingered: ActionRequest?
        DispatchQueue.global().async {
            lingered = broker.next(wait: 10)
            lingering.fulfill()
        }
        usleep(200_000)
        broker.disconnect(because: "the agent's VM stopped while running this")
        wait(for: [inFlightDone, lingering], timeout: 5)
        XCTAssertEqual(inFlight, .failure("the agent's VM stopped while running this"))
        XCTAssertNil(lingered)
        XCTAssertFalse(broker.isAppConnected)

        var probe: ActionOutcome?
        let probeDone = expectation(description: "probe")
        DispatchQueue.global().async {
            probe = broker.notify(event: "vm_exec", params: ["command": "hermes --version"], timeout: 30)
            probeDone.fulfill()
        }
        usleep(200_000)
        let fresh = try XCTUnwrap(broker.next(wait: 5))
        XCTAssertEqual(fresh.action, "vm_exec")
        XCTAssertTrue(broker.complete(id: fresh.id, result: .success(Data("{}".utf8))))
        wait(for: [probeDone], timeout: 5)
        XCTAssertEqual(probe, .success(Data("{}".utf8)))
    }

    private func seconds(_ body: () -> Void) -> TimeInterval {
        let began = Date()
        body()
        return Date().timeIntervalSince(began)
    }

    func testOnlyTheFirstCallWaitsLongForATelegramThatIsGone() {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 0.2, reconnectWait: 1.2, laterReconnectWait: 0.1)
        _ = broker.next(wait: 0)
        usleep(300_000)
        XCTAssertFalse(broker.isAppConnected)
        let gone = ActionOutcome.failure(ActionBrokerError.appNotConnected.description)
        let first = seconds { XCTAssertEqual(broker.call(action: "unread_count", paramsJSON: Data("{}".utf8)), gone) }
        XCTAssertGreaterThan(first, 1.1, "Telegram may be restarting, so the first call gives it time")
        for _ in 0 ..< 3 {
            let later = seconds { XCTAssertEqual(broker.call(action: "unread_count", paramsJSON: Data("{}".utf8)), gone) }
            XCTAssertLessThan(later, 0.6, "the wait already ran out once; five calls don't wait five times")
        }
        XCTAssertLessThan(seconds { XCTAssertFalse(broker.waitForReconnect()) }, 0.6, "a file or a widget shares that wait")
        _ = broker.next(wait: 0)
        XCTAssertTrue(broker.isAppConnected)
        usleep(300_000)
        let again = seconds { XCTAssertEqual(broker.call(action: "unread_count", paramsJSON: Data("{}".utf8)), gone) }
        XCTAssertGreaterThan(again, 1.1, "Telegram came back and left again: that is a new wait")
    }

    func testCallsThatArriveWhileOneWaitsShareItsDeadline() {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 0.2, reconnectWait: 1.2, laterReconnectWait: 0.1)
        _ = broker.next(wait: 0)
        usleep(300_000)
        let began = Date()
        let finished = DispatchGroup()
        let lock = NSLock()
        var ended: [TimeInterval] = []
        for delay in [0.0, 0.5, 0.9] {
            finished.enter()
            DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                _ = broker.call(action: "unread_count", paramsJSON: Data("{}".utf8))
                lock.lock()
                ended.append(Date().timeIntervalSince(began))
                lock.unlock()
                finished.leave()
            }
        }
        XCTAssertEqual(finished.wait(timeout: .now() + 10), .success)
        XCTAssertEqual(ended.count, 3)
        XCTAssertLessThan(ended.max() ?? 9, 1.9, "a call that came 0.9 s into the wait ends with it, not 1.2 s after it came: \(ended)")
    }

    func testATelegramThatLeftLongAgoIsNotWaitedForLikeOneThatIsRestarting() throws {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 0.5, reconnectWait: 8, laterReconnectWait: 1, restartWindow: 0.3)
        _ = broker.next(wait: 0)
        usleep(1_200_000)
        let closed = seconds { XCTAssertEqual(broker.call(action: "unread_count", paramsJSON: Data("{}".utf8)), .failure(ActionBrokerError.appNotConnected.description)) }
        XCTAssertLessThan(closed, 4, "closed for longer than any restart takes")
        var outcome: ActionOutcome?
        let done = expectation(description: "call")
        DispatchQueue.global().async {
            outcome = broker.call(action: "unread_count", paramsJSON: Data("{}".utf8))
            done.fulfill()
        }
        usleep(100_000)
        let request = try XCTUnwrap(broker.next(wait: 5))
        XCTAssertTrue(broker.complete(id: request.id, result: .success(Data("{}".utf8))))
        wait(for: [done], timeout: 5)
        XCTAssertEqual(outcome, .success(Data("{}".utf8)), "one that comes back during the short wait is still used")
    }

    func testAWidgetSentBeforeTelegramEverConnectedWaitsForIt() {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 1.5, reconnectWait: 8, laterReconnectWait: 0.1)
        let done = expectation(description: "wait")
        var connected = false
        DispatchQueue.global().async {
            connected = broker.waitForReconnect()
            done.fulfill()
        }
        usleep(300_000)
        _ = broker.next(wait: 0)
        wait(for: [done], timeout: 10)
        XCTAssertTrue(connected)
        XCTAssertEqual(broker.call(action: "nonsense", paramsJSON: Data("{}".utf8)), .failure(ActionBrokerError.unknownAction("nonsense").description))
    }

    func testWaitForAppReturnsOnceTelegramPollsAgain() {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 0.2, reconnectWait: 5)
        XCTAssertFalse(broker.waitForApp(timeout: 0.1))
        _ = broker.next(wait: 0)
        usleep(300_000)
        let done = expectation(description: "wait")
        var connected = false
        DispatchQueue.global().async {
            connected = broker.waitForApp(timeout: 5)
            done.fulfill()
        }
        usleep(200_000)
        _ = broker.next(wait: 0)
        wait(for: [done], timeout: 5)
        XCTAssertTrue(connected, "a widget or file sent while Telegram restarts goes out once it reconnects")
        XCTAssertTrue(BackgroundTasks.notConnected.contains("call this tool again"))
    }

    func testRejectsUnknownActionsAndBadParams() {
        let broker = ActionBroker(journal: Journal(url: nil))
        _ = broker.next(wait: 0)
        XCTAssertEqual(broker.call(action: "delete_account", paramsJSON: Data("{}".utf8)), .failure(ActionBrokerError.unknownAction("delete_account").description))
        XCTAssertEqual(broker.call(action: "open_chat", paramsJSON: Data("[1]".utf8)), .failure("parameters must be a json object"))
        XCTAssertEqual(broker.call(action: "open_chat", paramsJSON: Data("not json".utf8)), .failure("parameters must be a json object"))
    }

    func testDeliversActionToAppAndReturnsResult() throws {
        let broker = ActionBroker(journal: Journal(url: nil))
        let app = FakeApp(broker: broker) { request in
            let params = request.json["params"] as? [String: Any]
            return .success(Data("{\"opened\":\"\(params?["chat"] as? String ?? "")\"}".utf8))
        }
        defer { app.stop() }
        app.waitUntilConnected()
        let outcome = broker.call(action: "open_chat", paramsJSON: Data("{\"chat\":\"42\"}".utf8))
        guard case let .success(data) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try JSONSerialization.jsonObject(with: data) as? [String: String], ["opened": "42"])
    }

    func testAgentActionsCarryTheirAccount() throws {
        let broker = ActionBroker(journal: Journal(url: nil))
        broker.account = { _ in "777" }
        var seen: [[String: Any]] = []
        let app = FakeApp(broker: broker) { request in
            seen.append(request.json["params"] as? [String: Any] ?? [:])
            return .success(Data("{}".utf8))
        }
        defer { app.stop() }
        app.waitUntilConnected()
        _ = broker.call(action: "open_chat", paramsJSON: Data("{\"chat\":\"42\",\"_account\":\"1\"}".utf8), fromAgent: true)
        _ = broker.call(action: "open_chat", paramsJSON: Data("{\"chat\":\"42\",\"_account\":\"1\"}".utf8))
        XCTAssertEqual(seen.first?["_account"] as? String, "777")
        XCTAssertNil(seen.last?["_account"])
    }

    func testRequeuedActionReachesTheNextConnection() throws {
        let broker = ActionBroker(journal: Journal(url: nil))
        _ = broker.next(wait: 0)
        var outcome: ActionOutcome?
        let done = expectation(description: "call")
        DispatchQueue.global().async {
            outcome = broker.call(action: "unread_count", paramsJSON: Data("{}".utf8))
            done.fulfill()
        }
        let lost = try XCTUnwrap(broker.next(wait: 5))
        broker.requeue(lost)
        let retried = try XCTUnwrap(broker.next(wait: 5))
        XCTAssertEqual(retried.id, lost.id)
        XCTAssertTrue(broker.complete(id: retried.id, result: .success(Data("{}".utf8))))
        wait(for: [done], timeout: 5)
        XCTAssertEqual(outcome, .success(Data("{}".utf8)))
        broker.requeue(retried)
        XCTAssertNil(broker.next(wait: 0))
    }

    func testAnApprovalCardNobodyAnsweredIsUnansweredNotDeclined() {
        let broker = ActionBroker(journal: Journal(url: nil))
        var replies: [ActionOutcome] = [
            .success(Data(#"{"approved":true}"#.utf8)),
            .success(Data(#"{"approved":false}"#.utf8)),
            .failure("The user declined this request."),
            .success(Data(#"{"approved":false,"answered":false}"#.utf8)),
        ]
        var seen: [[String: Any]] = []
        let lock = NSLock()
        let app = FakeApp(broker: broker) { request in
            lock.lock()
            defer { lock.unlock() }
            seen.append(request.json["params"] as? [String: Any] ?? [:])
            return replies.removeFirst()
        }
        defer { app.stop() }
        app.waitUntilConnected()
        XCTAssertEqual(broker.approve(title: "Let the agent install a plugin?", text: "why", account: "438078-6"), .allowed)
        XCTAssertEqual(broker.approve(title: "t", text: "x", account: "438078-6"), .declined)
        XCTAssertEqual(broker.approve(title: "t", text: "x", account: "438078-6"), .declined)
        XCTAssertEqual(broker.approve(title: "t", text: "x", account: "438078-6"), .unanswered, "a card that expired in Telegram is not a no")
        lock.lock()
        XCTAssertEqual(seen.first?["_account"] as? String, "438078-6", "Telegram learns which conversation asked")
        lock.unlock()
    }

    func testAppErrorsPropagate() {
        let broker = ActionBroker(journal: Journal(url: nil))
        let app = FakeApp(broker: broker) { _ in .failure("chat 777000 is never available to the agent") }
        defer { app.stop() }
        app.waitUntilConnected()
        XCTAssertEqual(broker.call(action: "read_messages", paramsJSON: Data("{\"chat\":\"777000\"}".utf8)), .failure("chat 777000 is never available to the agent"))
    }

    func testTimesOutWhenAppNeverAnswers() {
        let broker = ActionBroker(journal: Journal(url: nil), timeouts: ["send_message": 0.3])
        let app = FakeApp(broker: broker) { _ in nil }
        defer { app.stop() }
        app.waitUntilConnected()
        let started = Date()
        XCTAssertEqual(broker.call(action: "send_message", paramsJSON: Data("{\"chat\":\"1\",\"text\":\"x\"}".utf8)), .failure(ActionBrokerError.timedOut.description))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testFailsFastWhenTheAppStopsAnsweringMidAction() {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 0.3, timeouts: ["send_message": 30])
        let app = FakeApp(broker: broker) { _ in nil }
        app.waitUntilConnected()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { app.stop() }
        let started = Date()
        XCTAssertEqual(broker.call(action: "send_message", paramsJSON: Data("{\"chat\":\"1\",\"text\":\"x\"}".utf8)), .failure(ActionBrokerError.appStopped.description))
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "no waiting for the 30 s timeout once Telegram is gone")
    }

    func testLateOrUnknownResultsAreRejected() {
        let broker = ActionBroker(journal: Journal(url: nil), timeouts: ["unread_count": 0.2])
        XCTAssertFalse(broker.complete(id: "nope", result: .success(Data("1".utf8))))
        var delivered: ActionRequest?
        let app = FakeApp(broker: broker) { request in
            delivered = request
            return nil
        }
        app.waitUntilConnected()
        _ = broker.call(action: "unread_count", paramsJSON: Data("{}".utf8))
        app.stop()
        let id = try? XCTUnwrap(delivered?.id)
        XCTAssertFalse(broker.complete(id: id ?? "", result: .success(Data("1".utf8))))
    }

    func testConnectionExpiresAfterGrace() {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 0.2)
        XCTAssertNil(broker.next(wait: 0))
        XCTAssertTrue(broker.isAppConnected)
        usleep(300_000)
        XCTAssertFalse(broker.isAppConnected)
    }

    func testRemembersWhichProcessPollsWhileItIsConnected() {
        let broker = ActionBroker(journal: Journal(url: nil), connectionGrace: 0.2)
        XCTAssertNil(broker.appProcess)
        XCTAssertNil(broker.next(wait: 0, peer: 4242))
        XCTAssertEqual(broker.appProcess, 4242)
        XCTAssertNil(broker.next(wait: 0, peer: -1))
        XCTAssertEqual(broker.appProcess, 4242)
        XCTAssertNil(broker.next(wait: 0, peer: 5151))
        XCTAssertEqual(broker.appProcess, 5151)
        usleep(300_000)
        XCTAssertNil(broker.appProcess)
    }

    func testSocketWriterReportsThePeerOfALocalSocket() {
        var pair: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        defer {
            close(pair[0])
            close(pair[1])
        }
        XCTAssertEqual(SocketWriter(fd: pair[0]).peer, getpid())
        var pipes: [Int32] = [0, 0]
        XCTAssertEqual(pipe(&pipes), 0)
        defer {
            close(pipes[0])
            close(pipes[1])
        }
        XCTAssertEqual(SocketWriter(fd: pipes[1]).peer, -1)
    }

    func testConcurrentCallsKeepTheirOwnResults() {
        let broker = ActionBroker(journal: Journal(url: nil))
        let app = FakeApp(broker: broker) { request in
            let chat = (request.json["params"] as? [String: Any])?["chat"] as? String ?? ""
            return .success(Data("\"\(chat)\"".utf8))
        }
        defer { app.stop() }
        app.waitUntilConnected()
        var results = [String](repeating: "", count: 12)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 12) { index in
            if case let .success(data) = broker.call(action: "open_chat", paramsJSON: Data("{\"chat\":\"\(index)\"}".utf8)) {
                lock.lock()
                results[index] = String(data: data, encoding: .utf8) ?? ""
                lock.unlock()
            }
        }
        XCTAssertEqual(results, (0..<12).map { "\"\($0)\"" })
    }
}

final class ActionRoutesTests: XCTestCase {
    func testProxyRouteRoundTripsThroughClientSocketRoutes() throws {
        let broker = ActionBroker(journal: Journal(url: nil))
        let proxy = ProxyServer(config: .default, llmKey: nil, agentAPIKey: "k", journal: Journal(url: nil), usageURL: nil, broker: broker)
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        let client = ClientServer(socketURL: URL(fileURLWithPath: "/tmp/unused.sock"), link: link, model: "m", journal: Journal(url: nil), broker: broker)

        XCTAssertTrue(exchange("GET /v1/status HTTP/1.1\r\n\r\n", serve: client.serve).body.contains("\"appConnected\":false"))
        let notConnected = exchange("POST /harness/telegram/unread_count HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}", serve: proxy.serve)
        XCTAssertTrue(notConnected.body.contains("\"ok\":false"))

        let appLoop = Thread {
            while true {
                let next = exchange("GET /v1/actions/next?wait=2 HTTP/1.1\r\n\r\n", serve: client.serve)
                guard next.head.hasPrefix("HTTP/1.1 200"),
                      let object = try? JSONSerialization.jsonObject(with: Data(next.body.utf8)) as? [String: Any],
                      let id = object["id"] as? String else { continue }
                let reply = "{\"id\":\"\(id)\",\"ok\":true,\"result\":{\"unread\":7,\"action\":\"\(object["action"] as? String ?? "")\"}}"
                _ = exchange("POST /v1/actions/result HTTP/1.1\r\nContent-Length: \(reply.utf8.count)\r\n\r\n\(reply)", serve: client.serve)
                return
            }
        }
        appLoop.start()
        let deadline = Date().addingTimeInterval(5)
        while !broker.isAppConnected && Date() < deadline { usleep(10_000) }
        XCTAssertTrue(exchange("GET /v1/status HTTP/1.1\r\n\r\n", serve: client.serve).body.contains("\"appConnected\":true"))

        let result = exchange("POST /harness/telegram/unread_count HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}", serve: proxy.serve)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.body.utf8)) as? [String: Any])
        XCTAssertEqual(object["ok"] as? Bool, true)
        XCTAssertEqual(object["result"] as? [String: AnyHashable], ["unread": 7, "action": "unread_count"])

        let stale = "{\"id\":\"missing\",\"ok\":true,\"result\":1}"
        XCTAssertTrue(exchange("POST /v1/actions/result HTTP/1.1\r\nContent-Length: \(stale.utf8.count)\r\n\r\n\(stale)", serve: client.serve).head.hasPrefix("HTTP/1.1 404"))
    }

    func testIdleAppPollGetsNoContent() {
        let broker = ActionBroker(journal: Journal(url: nil))
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        let client = ClientServer(socketURL: URL(fileURLWithPath: "/tmp/unused.sock"), link: link, model: "m", journal: Journal(url: nil), broker: broker)
        XCTAssertTrue(exchange("GET /v1/actions/next?wait=0.1 HTTP/1.1\r\n\r\n", serve: client.serve).head.hasPrefix("HTTP/1.1 204"))
    }

    func testProxyWithoutBrokerRefusesTelegramActions() {
        let proxy = ProxyServer(config: .default, llmKey: nil, agentAPIKey: "k", journal: Journal(url: nil), usageURL: nil)
        let result = exchange("POST /harness/telegram/send_message HTTP/1.1\r\nContent-Length: 2\r\n\r\n{}", serve: proxy.serve)
        XCTAssertTrue(result.body.contains("\"ok\":false"))
    }
}

final class GuestFilesTests: XCTestCase {
    private let proxy = ProxyServer(config: .default, llmKey: "sk-or-real-secret", agentAPIKey: "agent-key-0123456789", journal: Journal(url: nil), usageURL: nil)

    func testServesGuestFilesWithoutSecrets() throws {
        for name in ["harness_mcp.py", "SOUL.md", "opencode.json"] {
            let result = exchange("GET /harness/files/\(name) HTTP/1.1\r\n\r\n", serve: proxy.serve)
            XCTAssertTrue(result.head.hasPrefix("HTTP/1.1 200"), name)
            XCTAssertFalse(result.body.contains("sk-or-real-secret"), name)
            XCTAssertFalse(result.body.contains("agent-key-0123456789"), name)
        }
        XCTAssertTrue(exchange("GET /harness/files/../config.json HTTP/1.1\r\n\r\n", serve: proxy.serve).head.hasPrefix("HTTP/1.1 404"))
        XCTAssertTrue(exchange("GET /harness/files/journal.log HTTP/1.1\r\n\r\n", serve: proxy.serve).head.hasPrefix("HTTP/1.1 404"))
    }

    func testOpenCodeUsesTheProxyAndPlaceholderKey() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(GuestFiles.openCodeConfig(model: "anthropic/claude-sonnet-5.5").utf8)) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "harness/anthropic/claude-sonnet-5.5")
        XCTAssertEqual(object["autoupdate"] as? Bool, false)
        let provider = try XCTUnwrap((object["provider"] as? [String: Any])?["harness"] as? [String: Any])
        XCTAssertEqual(provider["npm"] as? String, "@ai-sdk/openai-compatible")
        let options = try XCTUnwrap(provider["options"] as? [String: Any])
        XCTAssertEqual(options["baseURL"] as? String, "http://127.0.0.1:8080/llm/v1")
        XCTAssertEqual(options["apiKey"] as? String, "vm-placeholder")
        XCTAssertEqual(options["headers"] as? [String: String], ["X-Harness-Client": "opencode"])
    }

    func testProxyLabelsTheGuestClient() {
        XCTAssertEqual(ProxyServer.clientLabel(HTTPRequest(method: "POST", target: "/llm/v1/chat/completions", headers: [("x-harness-client", "opencode")], body: Data())), " from opencode")
        XCTAssertEqual(ProxyServer.clientLabel(HTTPRequest(method: "POST", target: "/llm/v1/chat/completions", headers: [("X-Harness-Client", "evil\n[run] fake")], body: Data())), " from evilrunfake")
        XCTAssertEqual(ProxyServer.clientLabel(HTTPRequest(method: "POST", target: "/llm/v1/chat/completions", headers: [], body: Data())), "")
    }

    func testBootstrapInstallsTelegramMCPAndPersona() {
        let script = GuestScripts.bootstrap(config: .default, agentAPIKey: "agent-key-0123456789")
        XCTAssertTrue(script.contains("fetch harness_mcp.py"))
        XCTAssertTrue(script.contains("$HOME/.hermes/SOUL.md"))
        XCTAssertTrue(script.contains("hermes config set mcp_servers.telegram.command /usr/bin/python3"))
        XCTAssertTrue(script.contains("mcp_servers.telegram.args '[\"/home/hermes/.harness/harness_mcp.py\", \"telegram\", \"parallel=read_messages,"), "Telegram reads run in parallel")
        XCTAssertTrue(script.contains(", \"wait=\(ToolCatalog.telegram.serialWait)\"]'"), "and a write that waited too long is refused")
        XCTAssertTrue(script.contains("mcp_servers.telegram.supports_parallel_tool_calls true"))
        XCTAssertTrue(script.contains("mcp_servers.mac.args '[\"/home/hermes/.harness/harness_mcp.py\", \"mac\"]'"))
    }

    func testBootstrapRepairsDamagedHermesDatabasesBeforeTheGatewayStarts() {
        let script = GuestScripts.bootstrap(config: .default, agentAPIKey: "agent-key-0123456789")
        guard let repair = script.range(of: "repair_db.py\" \"$HOME/.hermes\""), let firstFetch = script.range(of: "fetch harness_mcp.py") else {
            return XCTFail("the bootstrap must run the database repair")
        }
        XCTAssertLessThan(repair.lowerBound, firstFetch.lowerBound)
        let source = GuestFiles.file(named: "repair_db.py", config: .default) ?? ""
        XCTAssertTrue(source.contains("PRAGMA quick_check"))
        XCTAssertTrue(source.contains(".malformed-"))
    }

    func testProvisioningInstallsOpenCodeAndHardensApt() {
        let userData = GuestScripts.userData(config: .default)
        XCTAssertTrue(userData.contains("opencode.ai/install"))
        XCTAssertTrue(userData.contains("--no-modify-path"))
        XCTAssertTrue(userData.contains("Acquire::ForceIPv4"))
        XCTAssertTrue(userData.contains("unattended-upgrades.service"))
        XCTAssertTrue(userData.contains("/home/hermes/.opencode/bin"))
        XCTAssertTrue(userData.contains("ln -sf /home/hermes/.opencode/bin/opencode /usr/local/bin/opencode"))
    }
}

final class TelegramMCPServerTests: WidgetCompilerTestCase {
    private var listenFd: Int32 = -1
    private var port: UInt16 = 0
    private var broker: ActionBroker!
    private var proxy: ProxyServer!
    private var scriptURL: URL!
    private var executor: RecordingExecutor!
    private var macConfirmations: [MacConfirmation] = []

    override func setUpWithError() throws {
        broker = ActionBroker(journal: Journal(url: nil), timeouts: ActionBroker.actions.mapValues { _ in 2 })
        executor = RecordingExecutor()
        let macScripts = MacScriptBroker(permissions: { MacPermissions() }, executor: executor, journal: Journal(url: nil)) { [weak self] confirmation in
            self?.macConfirmations.append(confirmation)
            return false
        }
        proxy = ProxyServer(config: .default, llmKey: nil, agentAPIKey: "k", journal: Journal(url: nil), usageURL: nil, broker: broker, macScripts: macScripts)
        listenFd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listenFd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(listenFd, 8), 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listenFd, $0, &length) }
        }
        port = UInt16(bigEndian: address.sin_port)
        let fd = listenFd
        let proxy = proxy!
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                proxy.accept(fd: client)
            }
        }
        scriptURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("harness_mcp_\(getpid()).py")
        try GuestFiles.harnessMCP.write(to: scriptURL, atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        close(listenFd)
        try? FileManager.default.removeItem(at: scriptURL)
    }

    private func runServer(_ messages: [[String: Any]], service: String = "telegram", arguments: [String] = [], guestHome: URL? = nil) throws -> [[String: Any]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", scriptURL.path, service] + arguments
        process.environment = ["HARNESS_URL": "http://127.0.0.1:\(port)/harness/"]
        if let guestHome { process.environment?["HOME"] = guestHome.path }
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        var payload = Data()
        for message in messages {
            payload.append(try JSONSerialization.data(withJSONObject: message))
            payload.append(Data("\n".utf8))
        }
        payload.append(Data("garbage\n\n".utf8))
        input.fileHandleForWriting.write(payload)
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    private func text(_ reply: [String: Any]) -> (String, Bool) {
        let result = reply["result"] as? [String: Any]
        let content = (result?["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        return (content, result?["isError"] as? Bool ?? true)
    }

    func testHandshakeAndToolList() throws {
        let replies = try runServer([
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"]]],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list"],
            ["jsonrpc": "2.0", "id": 3, "method": "ping"],
            ["jsonrpc": "2.0", "id": 4, "method": "resources/list"]
        ])
        XCTAssertEqual(replies.count, 4)
        let initialize = try XCTUnwrap(replies[0]["result"] as? [String: Any])
        XCTAssertEqual(initialize["protocolVersion"] as? String, "2025-06-18")
        let tools = try XCTUnwrap((replies[1]["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), Set(ActionBroker.actions.keys).union(["open_attachment"]))
        for tool in tools {
            XCTAssertEqual((tool["inputSchema"] as? [String: Any])?["type"] as? String, "object")
        }
        XCTAssertNotNil(replies[2]["result"])
        XCTAssertEqual((replies[3]["error"] as? [String: Any])?["code"] as? Int, -32601)
    }

    func testProjectsAreSentThroughGuestMCPByIdWithoutSource() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("widgets"), withIntermediateDirectories: true)
        let journal = Journal(url: nil)
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: journal, connect: FakeHermes().connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        _ = try link.message(chat: "42", text: "Make a pinball game")
        let tasks = BackgroundTasks(journal: journal, link: { link }, isAppConnected: { true }, deliver: { _ in false })
        var sent: [[String: Any]] = []
        tasks.divertDelivery = { message in
            sent.append(message["widget"] as? [String: Any] ?? [:])
            return true
        }
        proxy.tools.register("widgets", WidgetToolHandler(tasks: tasks, library: nil, journal: journal))
        func call(_ tool: String, _ name: String) throws -> (String, Bool) {
            let request: [String: Any] = ["id": 1, "method": "tools/call", "params": ["name": tool, "arguments": ["name": name]]]
            let reply = try XCTUnwrap(runServer([request], service: "widgets", guestHome: root).first)
            return text(reply)
        }
        for _ in 0..<2 {
            let reply = try call("send_widget", "assistant.pinball")
            XCTAssertFalse(reply.1, reply.0)
        }
        XCTAssertEqual(sent.count, 2)
        for widget in sent {
            XCTAssertEqual(Set(widget.keys), ["project", "width", "height"])
            XCTAssertEqual(widget["project"] as? String, "assistant.pinball")
        }
        XCTAssertTrue(try call("check_widget", "assistant.pinball").0.contains("addon_check"))
        XCTAssertEqual(sent.count, 2)
    }

    func testSavedWidgetSendAndResendThroughGuestMCP() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("widgets/calculator")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = try XCTUnwrap(LoomWidget.example("calculator"))
        let file = folder.appendingPathComponent("widget.loom")
        try source.write(to: file, atomically: true, encoding: .utf8)

        let journal = Journal(url: nil)
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: journal, connect: FakeHermes().connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        _ = try link.message(chat: "42", text: "Make a calculator")
        let library = WidgetLibrary(directory: root.appendingPathComponent("backups"))
        let tasks = BackgroundTasks(journal: journal, link: { link }, isAppConnected: { true }, deliver: { _ in false })
        var sent: [String] = []
        tasks.divertDelivery = { message in
            let widget = message["widget"] as? [String: Any]
            XCTAssertEqual(widget?["name"] as? String, "calculator")
            sent.append(widget?["loom"] as? String ?? "")
            return true
        }
        proxy.tools.register("widgets", WidgetToolHandler(tasks: tasks, library: library, journal: journal))
        func call(_ tool: String, _ name: String) throws -> (String, Bool) {
            let request: [String: Any] = ["id": 1, "method": "tools/call", "params": ["name": tool, "arguments": ["name": name]]]
            let reply = try XCTUnwrap(runServer([request], service: "widgets", guestHome: root).first)
            return text(reply)
        }

        XCTAssertFalse(try call("check_widget", file.path).1)
        let preview = try call("preview_widget", "~/widgets/calculator/widget.loom")
        XCTAssertFalse(preview.1, preview.0)
        XCTAssertTrue(preview.0.contains("previews"))
        for _ in 0..<2 {
            let reply = try call("send_widget", "calculator")
            XCTAssertFalse(reply.1, reply.0)
        }
        XCTAssertEqual(sent, [source, source])
        let backup = try XCTUnwrap(library.bundle("calculator"))
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzOf", root.appendingPathComponent("backups/calculator.tar.gz").path, "calculator/widget.loom"]
        let output = Pipe()
        tar.standardOutput = output
        try tar.run()
        XCTAssertEqual(output.fileHandleForReading.readDataToEndOfFile(), Data(source.utf8))
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        try "Blink()".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(try call("send_widget", "calculator").1)
        XCTAssertEqual(library.bundle("calculator"), backup)
        for name in ["missing", "../calculator", file.deletingLastPathComponent().path] {
            XCTAssertTrue(try call("send_widget", name).1)
        }
        try Data(repeating: 65, count: LoomWidget.maxSourceBytes + 1).write(to: file)
        XCTAssertTrue(try call("check_widget", "calculator").0.contains("64 KB"))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: scriptURL)
        XCTAssertTrue(try call("send_widget", "calculator").1)
        XCTAssertEqual(sent.count, 2)
    }

    func testMacToolsComeFromTheHarnessAndRespectPermissions() throws {
        let replies = try runServer([
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list"],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "show_notification", "arguments": ["title": "Hi", "text": "From the VM"]]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "open_link", "arguments": ["url": "https://telegram.org/faq"]]],
            ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "open_link", "arguments": ["url": "file:///etc/passwd"]]],
            ["jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": ["name": "run_shell", "arguments": ["command": "rm -rf ~"]]]
        ], service: "mac")
        XCTAssertEqual(replies.count, 6)
        XCTAssertEqual(((replies[0]["result"] as? [String: Any])?["serverInfo"] as? [String: Any])?["name"] as? String, "mac")
        let tools = try XCTUnwrap((replies[1]["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, MacScripts.all.map(\.name))
        XCTAssertEqual(text(replies[2]).0, "\"done\"")
        XCTAssertFalse(text(replies[2]).1)
        XCTAssertEqual(text(replies[3]).0, "The user declined this request.")
        XCTAssertEqual(macConfirmations.map(\.script), ["open_link"])
        XCTAssertTrue(text(replies[4]).0.contains("https"))
        XCTAssertEqual(text(replies[5]).0, "unknown tool run_shell")
        XCTAssertEqual(executor.calls.map(\.1), [["Hi", "From the VM"]])
    }

    func testToolCallsGoThroughBrokerToApp() throws {
        let app = FakeApp(broker: broker) { request in
            switch request.action {
            case "list_chats": return .success(Data("[{\"id\":\"1\",\"title\":\"Мама\"}]".utf8))
            case "send_message": return .failure("the user declined to send this message")
            default: return .failure("not allowed by your Telegram permissions: \(request.action)")
            }
        }
        defer { app.stop() }
        app.waitUntilConnected()
        let replies = try runServer([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "list_chats", "arguments": ["limit": 5]]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "send_message", "arguments": ["chat": "1", "text": "hi"]]],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "read_messages", "arguments": ["chat": "777000"]]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "delete_account", "arguments": ["chat": "1"]]]
        ])
        XCTAssertEqual(replies.count, 4)
        let list = text(replies[0])
        XCTAssertFalse(list.1)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(list.0.utf8)) as? [[String: String]], [["id": "1", "title": "Мама"]])
        XCTAssertEqual(text(replies[1]).0, "the user declined to send this message")
        XCTAssertTrue(text(replies[1]).1)
        XCTAssertTrue(text(replies[2]).0.contains("not allowed"))
        XCTAssertEqual(text(replies[3]).0, "unknown tool delete_account")
        XCTAssertEqual(app.handled, ["list_chats", "send_message", "read_messages"])
    }

    func testTelegramReadsRunTogetherButSendsKeepTheirOrder() throws {
        let lock = NSLock()
        var running = true
        let partner = DispatchSemaphore(value: 0)
        let broker = self.broker!
        Thread {
            while lock.withLock({ running }) {
                guard let request = broker.next(wait: 0.2) else { continue }
                DispatchQueue.global().async {
                    switch request.action {
                    case "get_messages":
                        partner.signal()
                        _ = broker.complete(id: request.id, result: .success(Data("[]".utf8)))
                    default:
                        let together = partner.wait(timeout: .now() + 1.5) == .success
                        _ = broker.complete(id: request.id, result: .success(Data("\"\(together ? "together" : "alone")\"".utf8)))
                    }
                }
            }
        }.start()
        defer { lock.withLock { running = false } }
        let deadline = Date().addingTimeInterval(5)
        while !broker.isAppConnected && Date() < deadline {
            usleep(10_000)
        }
        let arguments = ToolCatalog.telegram.serverArguments
        let reads = try runServer([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "read_messages", "arguments": ["chat": "1"]]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "get_messages", "arguments": ["chat": "1", "message_ids": [1]]]]
        ], arguments: arguments)
        XCTAssertEqual(reads.first { $0["id"] as? Int == 1 }.map(text)?.0, "\"together\"", "two reads in one turn run at the same time")
        let sends = try runServer([
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "send_message", "arguments": ["chat": "1", "text": "first"]]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "get_messages", "arguments": ["chat": "1", "message_ids": [1]]]]
        ], arguments: arguments)
        XCTAssertEqual(sends.first { $0["id"] as? Int == 3 }.map(text)?.0, "\"alone\"", "a send finishes before the next call starts, so two sends can't swap places")
    }

    func testASendQueuedTooLongBehindAConfirmationIsRefusedWithoutRunning() throws {
        let lock = NSLock()
        var running = true
        var seen: [String] = []
        let broker = self.broker!
        Thread {
            while lock.withLock({ running }) {
                guard let request = broker.next(wait: 0.2) else { continue }
                let text = (request.json["params"] as? [String: Any])?["text"] as? String ?? ""
                lock.withLock { seen.append(text) }
                DispatchQueue.global().async {
                    Thread.sleep(forTimeInterval: text == "first" ? 1.2 : 0)
                    _ = broker.complete(id: request.id, result: .success(Data("\"sent \(text)\"".utf8)))
                }
            }
        }.start()
        defer { lock.withLock { running = false } }
        let deadline = Date().addingTimeInterval(5)
        while !broker.isAppConnected && Date() < deadline {
            usleep(10_000)
        }
        XCTAssertTrue(ToolCatalog.telegram.serverArguments.contains("wait=50"), "Hermes gives a call 240 s from when it sends it; a confirmation can take 190 s of that")
        let replies = try runServer([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "send_message", "arguments": ["chat": "1", "text": "first"]]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "send_message", "arguments": ["chat": "1", "text": "second"]]]
        ], arguments: ["parallel=read_messages", "wait=0.5"])
        XCTAssertEqual(replies.first { $0["id"] as? Int == 1 }.map(text)?.0, "\"sent first\"")
        let late = try XCTUnwrap(replies.first { $0["id"] as? Int == 2 }.map(text))
        XCTAssertTrue(late.1 && late.0.hasPrefix("Not run"), "the agent's timer for it may already have run out, so it isn't sent behind the agent's back: \(late.0)")
        XCTAssertEqual(lock.withLock { seen }, ["first"], "the late send never reached Telegram")
    }

    func testToolCallWhenAppIsClosed() throws {
        let replies = try runServer([
            ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "unread_count", "arguments": [:]]]
        ])
        XCTAssertEqual(text(replies[0]).0, ActionBrokerError.appNotConnected.description)
        XCTAssertTrue(text(replies[0]).1)
    }
}

final class TelegramPermissionsTests: XCTestCase {
    func testEditsRoundTripInTheAppSchema() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("perm-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var permissions = try TelegramPermissions.load(from: url)
        XCTAssertEqual(permissions, TelegramPermissions())
        try permissions.apply(["set", "read_messages", "allow"])
        try permissions.apply(["block", "@Bank"])
        try permissions.apply(["block", "@bank"])
        try permissions.apply(["max-messages", "10"])
        try permissions.save(to: url)
        let loaded = try TelegramPermissions.load(from: url)
        XCTAssertEqual(loaded.actions["read_messages"], "allow")
        XCTAssertEqual(loaded.blockedChats, ["@bank"])
        XCTAssertEqual(loaded.maxMessages, 10)
        var info = stat()
        XCTAssertEqual(stat(url.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        XCTAssertThrowsError(try permissions.apply(["set", "delete_account", "allow"]))
        XCTAssertThrowsError(try permissions.apply(["set", "send_message", "always"]))
        XCTAssertFalse(permissions.fullAccess, "Full Access is off until the user turns it on")
        XCTAssertTrue(permissions.summary.contains("Full access: off"))
        try permissions.apply(["full-access", "on"])
        XCTAssertTrue(permissions.summary.contains("Full access: on (what you ask for runs without asking, sending included"))
        XCTAssertFalse(permissions.summary.contains("send_message"), "the per-action rules don't apply under Full Access, so they aren't listed")
        try permissions.save(to: url)
        XCTAssertTrue(try TelegramPermissions.load(from: url).fullAccess, "a choice saved by this version is kept")
        try Data("{\"enabled\":true,\"fullAccess\":true,\"blockedChats\":[\"@bank\"]}".utf8).write(to: url)
        let legacy = try TelegramPermissions.load(from: url)
        XCTAssertFalse(legacy.fullAccess, "an \"on\" stored while Full Access was the default and still asked before sending is not carried over")
        XCTAssertEqual(legacy.blockedChats, ["@bank"])
        XCTAssertEqual(legacy.json["version"] as? Int, TelegramPermissions.version)
        try permissions.apply(["full-access", "off"])
        try permissions.apply(["set", "delete_messages", "deny"])
        try permissions.save(to: url)
        let limited = try TelegramPermissions.load(from: url)
        XCTAssertFalse(limited.fullAccess)
        XCTAssertEqual(limited.actions["delete_messages"], "deny")
        XCTAssertTrue(limited.summary.contains("delete_messages   deny"))
        XCTAssertThrowsError(try permissions.apply(["full-access", "maybe"]))
        XCTAssertEqual(Set(ActionBroker.actions.keys), Set(TelegramCatalog.mcpTools.compactMap { $0["name"] as? String }))
        try permissions.apply(["reset"])
        XCTAssertEqual(permissions, TelegramPermissions())
    }
}

final class RecordingExecutor: MacScriptExecutor {
    private let lock = NSLock()
    private var recorded: [(String, [String])] = []
    var result: Result<String, MacScriptError> = .success("done")

    var calls: [(String, [String])] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func run(source: String, arguments: [String], timeout: TimeInterval) -> Result<String, MacScriptError> {
        lock.lock()
        recorded.append((source, arguments))
        lock.unlock()
        return result
    }
}

final class TelegramCatalogTests: XCTestCase {
    func testProxyNamesThePreviousToolCalls() throws {
        let turn: [String: Any] = ["messages": [["role": "user", "content": "x"], ["role": "assistant", "tool_calls": [["function": ["name": "skill_view"]], ["function": ["name": "mcp_telegram_chat_translation"]]]], ["role": "tool", "content": "{}"], ["role": "tool", "content": "{}"]]]
        XCTAssertEqual(ProxyServer.previousToolCalls(try JSONSerialization.data(withJSONObject: turn)), "skill_view, mcp_telegram_chat_translation")
        let named: [String: Any] = ["messages": [["role": "assistant", "tool_calls": [["function": ["name": "skill_view", "arguments": #"{"name": "telegram-screen"}"#]], ["function": ["name": "tool_call", "arguments": #"{"name": "mcp__telegram__read_messages", "arguments": {"chat": "Anna"}}"#]], ["function": ["name": "terminal", "arguments": #"{"command": "ls ~/secret"}"#]]]], ["role": "tool", "content": "{}"]]]
        XCTAssertEqual(ProxyServer.previousToolCalls(try JSONSerialization.data(withJSONObject: named)), "skill_view(telegram-screen), tool_call(mcp__telegram__read_messages), terminal", "the journal names the skill or tool looked up, never any other argument")
        let batched: [String: Any] = ["messages": [["role": "assistant", "tool_calls": [["function": ["name": "tool_call", "arguments": #"{"calls": [{"name": "mcp_telegram_list_folders", "arguments": {}}, {"name": "mcp_telegram_search_chats", "arguments": {"query": "x"}}]}"#]]]], ["role": "tool", "content": "{}"]]]
        XCTAssertEqual(ProxyServer.previousToolCalls(try JSONSerialization.data(withJSONObject: batched)), "tool_call(mcp_telegram_list_folders+mcp_telegram_search_chats)")
        let fresh: [String: Any] = ["messages": [["role": "assistant", "tool_calls": [["function": ["name": "a"]]]], ["role": "tool", "content": "{}"], ["role": "user", "content": "next"]]]
        XCTAssertNil(ProxyServer.previousToolCalls(try JSONSerialization.data(withJSONObject: fresh)))
    }

    func testCatalogDrivesToolsPermissionsAndTimeouts() {
        XCTAssertGreaterThanOrEqual(TelegramCatalog.tools.count, 60)
        XCTAssertEqual(Set(TelegramPermissions.defaultActions.keys), Set(TelegramCatalog.tools.map { $0.name }))
        XCTAssertEqual(ActionBroker.actions["download_media"], 300)
        let send = ToolCatalog.telegram.tools.first { $0["name"] as? String == "send_message" }
        let properties = (send?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]
        XCTAssertEqual((properties?["chat"] as? [String: Any])?["type"] as? String, "string")
        for tool in TelegramCatalog.tools {
            for name in tool.required {
                XCTAssertNotNil(tool.parameters[name], "\(tool.name).\(name)")
            }
            XCTAssertFalse(tool.parameters.values.contains { $0 is String }, tool.name)
        }
        let groups = Set(TelegramCatalog.groups.map { $0.id })
        XCTAssertTrue(TelegramCatalog.tools.allSatisfy { groups.contains($0.group) })
    }

    func testSelfTestRunsStepsAndCleansUp() {
        var calls: [(String, [String: Any])] = []
        var saved: [[String: Any]] = []
        let test = TelegramSelfTest(call: { action, params in
            calls.append((action, params))
            switch action {
            case "send_message":
                saved.append(["id": 50, "text": params["text"] as? String ?? ""])
                return .success(["sent": true])
            case "read_messages":
                return .success(["messages": saved])
            case "get_messages":
                return .success(["messages": [["id": 50]]])
            case "download_media":
                return .failure(TelegramSelfTest.Failure("no file"))
            default:
                return .success(["ok": true])
            }
        })
        test.pollInterval = 0
        test.runWrites()
        test.cleanUp()
        XCTAssertEqual(calls.last?.0, "delete_messages")
        XCTAssertEqual(calls.last?.1["message_ids"] as? [Int], [50])
        XCTAssertTrue(calls.contains { $0.0 == "delete_folder" })
        XCTAssertFalse(calls.contains { ["leave_chat", "block_user", "clear_history", "call", "update_profile"].contains($0.0) })
    }

    func testAccountChangesCleanUpWhatTheyCreate() {
        var actions: [String] = []
        let test = TelegramSelfTest(call: { action, params in
            actions.append(action)
            switch action {
            case "create_group":
                return .success(["created": ["id": "-1001"]])
            case "create_channel":
                return .success(["created": ["id": "-1002"]])
            case "create_topic":
                return .success(["topic": 3])
            case "chat_info":
                return .success(["is_member": params["chat"] as? String == "-1001", "is_owner": true, "forum": true])
            default:
                return .success(["ok": true])
            }
        })
        test.pollInterval = 0
        test.runAccountChanges()
        XCTAssertEqual(actions.filter { $0 == "delete_chat" }.count, 2)
        XCTAssertEqual(actions.filter { $0 == "join_chat" }.count, actions.filter { $0 == "leave_chat" }.count)
        XCTAssertEqual(actions.filter { $0 == "block_user" }.count, 2)
        XCTAssertFalse(actions.contains("call"))
    }

    func testContactRoundTripRestoresState() {
        var isContact = false
        var actions: [String] = []
        let test = TelegramSelfTest(call: { action, _ in
            actions.append(action)
            switch action {
            case "chat_info":
                return .success(["title": "Ann", "is_contact": isContact])
            case "add_contact":
                isContact = true
                return .success(["added": true])
            case "delete_contact":
                isContact = false
                return .success(["deleted": true])
            default:
                return .success([:])
            }
        })
        test.pollInterval = 0
        test.runContact("@ann")
        XCTAssertTrue(test.failures.isEmpty, "\(test.failures.map { $0.detail })")
        XCTAssertFalse(isContact)
        XCTAssertEqual(actions.filter { $0 == "add_contact" || $0 == "delete_contact" }, ["add_contact", "delete_contact"])
    }

    func testContactRefusesBots() {
        var actions: [String] = []
        let test = TelegramSelfTest(call: { action, _ in
            actions.append(action)
            return .success(["title": "GIF", "type": "bot", "is_contact": false])
        })
        test.runContact("@gif")
        XCTAssertEqual(actions, ["chat_info"])
        XCTAssertEqual(test.failures.count, 1)
    }
}
