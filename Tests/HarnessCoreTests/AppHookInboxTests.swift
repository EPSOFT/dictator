import XCTest
@testable import HarnessCore

final class AppHookInboxTests: XCTestCase {
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("hook-inbox-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func make() -> AppHooks {
        let hooks = AppHooks(url: directory.appendingPathComponent("hooks.json"), inboxURL: directory.appendingPathComponent("hook-inbox.json"), journal: Journal(url: nil))
        hooks.coalesce = 0.05
        hooks.retryDelay = 0.05
        return hooks
    }

    func testRemovingHooksDropsTheirQueuedMessagesFromDisk() throws {
        let hooks = make()
        hooks.coalesce = 60
        func create(agent: Int?) throws -> AppHook {
            try hooks.create(event: "message_received", instructions: "Summarize", title: nil, agent: agent, chats: ["11"], reportTo: "1-1").get()
        }
        let removed = try create(agent: nil)
        let agentHook = try create(agent: 1)
        let kept = try create(agent: 2)
        XCTAssertEqual(hooks.receive(.messageReceived, chat: "11", kind: "group", title: "Test", message: ["text": "fixture"]), 3)

        XCTAssertTrue(hooks.remove(id: removed.id))
        XCTAssertEqual(hooks.removeAll(agent: 1), 1)
        let reopened = make()
        XCTAssertEqual(reopened.pending(hook: removed.id), 0)
        XCTAssertEqual(reopened.pending(hook: agentHook.id), 0)
        XCTAssertEqual(reopened.pending(hook: kept.id), 1)
    }

    func testADeliveryIsAcceptedOnceAndRunsOnce() {
        let hooks = make()
        _ = hooks.create(event: "message_received", instructions: "Bugs only", title: nil, agent: nil, chats: ["-100"], reportTo: "1-2")
        var runs = 0
        hooks.run = { _, _ in
            runs += 1
            return .success(Automations.silentReply)
        }
        let first = hooks.receive(.messageReceived, chat: "-100", kind: "group", title: "Team", messages: [["id": 7, "from": "Ann", "text": "crash"]], delivery: "message_received:-100:7-7")
        let again = hooks.receive(.messageReceived, chat: "-100", kind: "group", title: "Team", messages: [["id": 7, "from": "Ann", "text": "crash"]], delivery: "message_received:-100:7-7")
        XCTAssertEqual(first.matched, 1)
        XCTAssertFalse(first.duplicate)
        XCTAssertTrue(again.duplicate)
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(hooks.pending(hook: 1), 0)
    }

    func testNewMessagesWaitForTheRunStillGoingInTheSameChatAndGoTogether() {
        let hooks = make()
        _ = hooks.create(event: "message_received", instructions: "Bugs only", title: nil, agent: nil, chats: ["-100"], reportTo: "1-2")
        let lock = NSLock()
        var prompts: [String] = []
        var running = 0
        var overlapped = false
        let release = DispatchSemaphore(value: 0)
        hooks.run = { _, prompt in
            lock.lock()
            running += 1
            overlapped = overlapped || running > 1
            prompts.append(prompt)
            let first = prompts.count == 1
            lock.unlock()
            if first {
                release.wait()
            }
            lock.lock()
            running -= 1
            lock.unlock()
            return .success(Automations.silentReply)
        }
        hooks.receive(.messageReceived, chat: "-100", kind: "group", title: "Team", message: ["id": 1, "from": "Ann", "text": "first"])
        XCTAssertTrue(waitFor { lock.lock(); defer { lock.unlock() }; return prompts.count == 1 })
        hooks.receive(.messageReceived, chat: "-100", kind: "group", title: "Team", message: ["id": 2, "from": "Ann", "text": "second"])
        Thread.sleep(forTimeInterval: 0.2)
        hooks.receive(.messageReceived, chat: "-100", kind: "group", title: "Team", message: ["id": 3, "from": "Ann", "text": "third"])
        Thread.sleep(forTimeInterval: 0.3)
        lock.lock()
        XCTAssertEqual(prompts.count, 1, "nothing else runs in this chat while the first run is going")
        lock.unlock()
        release.signal()
        XCTAssertTrue(waitFor { lock.lock(); defer { lock.unlock() }; return prompts.count == 2 })
        Thread.sleep(forTimeInterval: 0.3)
        lock.lock()
        XCTAssertEqual(prompts.count, 2, "the messages that waited go in one run")
        XCTAssertTrue(prompts.last?.contains("second") == true && prompts.last?.contains("third") == true)
        XCTAssertFalse(overlapped)
        lock.unlock()
        XCTAssertEqual(hooks.pending(hook: 1), 0)
    }

    private func waitFor(_ timeout: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition()
    }

    func testWaitingBatchesSurviveARestartAndRunAfterIt() {
        let before = make()
        _ = before.create(event: "message_received", instructions: "Bugs only", title: nil, agent: nil, chats: ["-100"], reportTo: "1-2")
        before.isReady = { false }
        before.run = { _, _ in
            XCTFail("the agent isn't ready")
            return .failure(HarnessFailure("not ready"))
        }
        _ = before.receive(.messageReceived, chat: "-100", kind: "group", title: "Team", messages: [["id": 9, "from": "Ann", "text": "the app crashes on launch"]], delivery: "message_received:-100:9-9")
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(before.pending(hook: 1), 1)

        let after = make()
        var prompts: [String] = []
        let ran = expectation(description: "ran after the restart")
        after.run = { _, prompt in
            prompts.append(prompt)
            ran.fulfill()
            return .success(Automations.silentReply)
        }
        XCTAssertEqual(after.pending(hook: 1), 1)
        XCTAssertTrue(after.receive(.messageReceived, chat: "-100", kind: "group", title: "Team", messages: [["id": 9, "from": "Ann", "text": "the app crashes on launch"]], delivery: "message_received:-100:9-9").duplicate)
        after.start()
        wait(for: [ran], timeout: 2)
        XCTAssertTrue(prompts.first?.contains("the app crashes on launch") == true)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(after.pending(hook: 1), 0)
    }

    func testABatchWaitsForTheAgentInsteadOfBeingDropped() {
        let hooks = make()
        _ = hooks.create(event: "message_received", instructions: "Tell me", title: nil, agent: nil, chats: nil, reportTo: "1-2")
        var ready = false
        let lock = NSLock()
        hooks.isReady = {
            lock.lock()
            defer { lock.unlock() }
            return ready
        }
        let ran = expectation(description: "ran once ready")
        hooks.run = { _, _ in
            ran.fulfill()
            return .success(Automations.silentReply)
        }
        hooks.receive(.messageReceived, chat: "5", kind: "private", title: "Landlord", message: ["id": 1, "from": "Landlord", "text": "Rent"])
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(hooks.pending(hook: 1), 1)
        lock.lock()
        ready = true
        lock.unlock()
        wait(for: [ran], timeout: 2)
    }

    func testAReportWaitsForTelegramWithoutRunningTheAgentAgain() {
        let hooks = make()
        _ = hooks.create(event: "message_received", instructions: "Tell me", title: nil, agent: nil, chats: nil, reportTo: "1-2")
        var runs = 0
        hooks.run = { _, _ in
            runs += 1
            return .success("The landlord wants the rent.")
        }
        var connected = false
        var delivered: [String] = []
        let lock = NSLock()
        let reported = expectation(description: "reported once Telegram is back")
        hooks.deliver = { params in
            lock.lock()
            defer { lock.unlock() }
            guard connected else {
                return false
            }
            delivered.append(params["text"] as? String ?? "")
            reported.fulfill()
            return true
        }
        hooks.receive(.messageReceived, chat: "5", kind: "private", title: "Landlord", message: ["id": 1, "from": "Landlord", "text": "Rent"])
        Thread.sleep(forTimeInterval: 0.3)
        lock.lock()
        connected = true
        lock.unlock()
        wait(for: [reported], timeout: 2)
        XCTAssertEqual(runs, 1)
        XCTAssertTrue(delivered.first?.contains("rent") == true)
    }

    func testNarrowingTheChatListDropsWaitingMessagesFromTheRemovedChatAfterReopen() throws {
        let hooks = make()
        hooks.coalesce = 60
        let hook = try hooks.create(event: "message_received", instructions: "Summarize", title: nil, agent: nil,
                                    chats: ["11", "12"], reportTo: "1-1").get()
        hooks.receive(.messageReceived, chat: "11", kind: "private", title: "Removed", message: ["text": "old fixture"])
        hooks.receive(.messageReceived, chat: "12", kind: "private", title: "Kept", message: ["text": "new fixture"])
        _ = try hooks.update(id: hook.id, chats: .some(["12"])).get()

        let inboxURL = directory.appendingPathComponent("hook-inbox.json")
        let inbox = try XCTUnwrap(StateFile.load(AppHookInbox.self, from: inboxURL, dates: true))
        let reopened = make()
        var ran: [String] = []
        reopened.run = { session, _ in
            ran.append(session)
            return .success(Automations.silentReply)
        }
        XCTAssertEqual(inbox.batches.map(\.chat), ["11", "12"])
        for batch in inbox.batches {
            reopened.flush(batch: batch.id)
        }
        XCTAssertEqual(ran, ["hook-\(hook.id)-12"])
        XCTAssertTrue(try XCTUnwrap(StateFile.load(AppHookInbox.self, from: inboxURL, dates: true)).batches.isEmpty)
    }

    func testNarrowingTheChatListDropsAnUndeliveredReportOnRetry() throws {
        let hooks = make()
        hooks.coalesce = 60
        hooks.retryDelay = 60
        let hook = try hooks.create(event: "message_received", instructions: "Summarize", title: nil, agent: nil,
                                    chats: ["11", "12"], reportTo: "1-1").get()
        hooks.receive(.messageReceived, chat: "11", kind: "private", title: "Removed", message: ["text": "fixture"])
        let inboxURL = directory.appendingPathComponent("hook-inbox.json")
        let inbox = try XCTUnwrap(StateFile.load(AppHookInbox.self, from: inboxURL, dates: true))
        let batch = try XCTUnwrap(inbox.batches.first)
        hooks.run = { _, _ in .success("Fixture report") }
        var deliveries = 0
        hooks.deliver = { _ in
            deliveries += 1
            return deliveries > 1
        }
        hooks.flush(batch: batch.id)
        XCTAssertEqual(deliveries, 1)
        XCTAssertNotNil(StateFile.load(AppHookInbox.self, from: inboxURL, dates: true)?.batches.first?.report)
        _ = try hooks.update(id: hook.id, chats: .some(["12"])).get()
        hooks.flush(batch: batch.id)
        XCTAssertEqual(deliveries, 1)
        XCTAssertTrue(try XCTUnwrap(StateFile.load(AppHookInbox.self, from: inboxURL, dates: true)).batches.isEmpty)
    }

    func testAFailingRunIsRetriedAndRecordsTheError() {
        let hooks = make()
        _ = hooks.create(event: "message_received", instructions: "Tell me", title: nil, agent: nil, chats: nil, reportTo: "1-2")
        var attempts = 0
        let ran = expectation(description: "second attempt")
        hooks.run = { _, _ in
            attempts += 1
            if attempts == 1 {
                return .failure(HarnessFailure("model timed out"))
            }
            ran.fulfill()
            return .success(Automations.silentReply)
        }
        hooks.receive(.messageReceived, chat: "5", kind: "private", title: "Landlord", message: ["id": 1, "from": "Landlord", "text": "Rent"])
        wait(for: [ran], timeout: 2)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(attempts, 2)
        XCTAssertNil(hooks.all.first?.lastError)
        XCTAssertNotNil(hooks.all.first?.lastDelivered)
    }

    func testTheStampChangesAcrossLaunchesEvenWhenTheRevisionMatches() {
        let first = AppHooks(url: nil, journal: Journal(url: nil), now: { Date(timeIntervalSince1970: 1_000) })
        let second = AppHooks(url: nil, journal: Journal(url: nil), now: { Date(timeIntervalSince1970: 2_000) })
        XCTAssertEqual(first.version, second.version)
        XCTAssertNotEqual(first.stamp, second.stamp)
    }
}
