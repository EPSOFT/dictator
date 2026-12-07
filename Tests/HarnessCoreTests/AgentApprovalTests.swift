import XCTest
@testable import HarnessCore

final class AgentApprovalTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-approval-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private static let approvalEvent = #"event: approval.request\#ndata: {"event":"approval.request","run_id":"chatcmpl-abc","request_id":"p1","execution_generation":3,"command":"rm -rf /tmp/build","description":"recursive delete","choices":["once","session","always","deny"],"session_id":"s"}\#n\#n"#

    private func approvalPosts(_ hermes: FakeHermes, count: Int = 1) -> [HTTPRequest] {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            let posts = hermes.requests.filter { $0.path.hasPrefix("/v1/runs/") }
            if posts.count >= count {
                return posts
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return hermes.requests.filter { $0.path.hasPrefix("/v1/runs/") }
    }

    func testAnApprovalInAStreamedTurnReachesTheUserAndTheAnswerGoesBackToThatRun() throws {
        let hermes = FakeHermes()
        hermes.events = { _ in AgentApprovalTests.approvalEvent + AgentApprovalTests.approvalEvent }
        let link = AgentLink(apiKey: "agent-key", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        var asked: [(String?, AgentApproval)] = []
        let lock = NSLock()
        link.approvalRequested = { key, approval in
            lock.lock()
            asked.append((key, approval))
            lock.unlock()
            return "once"
        }
        var progress: [[String: Any]] = []
        let reply = try link.message(chat: "42", text: "compute", onDelta: { _ in }, onProgress: { progress.append($0) })
        XCTAssertEqual(reply.text, "echo: compute")
        let posts = approvalPosts(hermes)
        XCTAssertEqual(posts.map(\.path), ["/v1/runs/chatcmpl-abc/approval"], "a replayed prompt is asked once")
        XCTAssertEqual(posts.first?.header("Authorization"), "Bearer agent-key")
        XCTAssertEqual(String(decoding: posts.first?.body ?? Data(), as: UTF8.self), #"{"choice":"once","execution_generation":3,"request_id":"p1"}"#)
        lock.lock()
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first?.0, "42")
        XCTAssertEqual(asked.first?.1, AgentApproval(runId: "chatcmpl-abc", requestId: "p1", generation: 3, command: "rm -rf /tmp/build", description: "recursive delete", choices: ["once", "session", "always", "deny"]))
        lock.unlock()
        XCTAssertFalse(progress.contains { $0["type"] as? String == "approval" }, "the prompt goes to the user's approval, not the activity feed")
    }

    func testWithoutAnApproverTheCommandIsDeniedAtOnceInsteadOfTimingOut() throws {
        let hermes = FakeHermes()
        hermes.events = { _ in #"event: approval.request\#ndata: {"run_id":"chatcmpl-x","request_id":"p9","command":"sudo reboot"}\#n\#n"# }
        let link = AgentLink(apiKey: "agent-key", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        _ = try link.message(chat: "42", text: "go", onDelta: { _ in })
        let posts = approvalPosts(hermes)
        XCTAssertEqual(posts.map(\.path), ["/v1/runs/chatcmpl-x/approval"])
        XCTAssertEqual(String(decoding: posts.first?.body ?? Data(), as: UTF8.self), #"{"choice":"deny","request_id":"p9"}"#, "without an authority generation the plain run answer is sent")
    }

    func testOnlyWellFormedRequestsBecomeApprovalsAndAnswersStayWithinTheOfferedChoices() throws {
        XCTAssertNil(SSEReply.progress(event: "approval.request", ["run_id": "../v1/admin", "request_id": "p1"]))
        XCTAssertNil(SSEReply.progress(event: "approval.request", ["run_id": "chatcmpl-a", "request_id": ""]))
        XCTAssertNil(SSEReply.progress(event: "approval.request", ["request_id": "p1"]))
        let long = String(repeating: "x", count: 5000)
        let event = try XCTUnwrap(SSEReply.progress(event: "approval.request", ["run_id": "chatcmpl-a", "request_id": "p1", "command": long, "choices": ["once", "yolo", "session"]]))
        let approval = try XCTUnwrap(AgentApproval(progress: event))
        XCTAssertEqual(approval.command.count, AgentApproval.commandLimit)
        XCTAssertEqual(approval.choices, ["once", "session", "deny"])
        XCTAssertEqual(approval.choice(for: .allowed), "once")
        XCTAssertEqual(approval.choice(for: .alwaysAllowed), "session")
        XCTAssertEqual(approval.choice(for: .declined), "deny")
        XCTAssertEqual(approval.choice(for: .unanswered), "deny", "an unanswered card denies at once instead of holding the command for 5 minutes")
        XCTAssertEqual(approval.choice(for: .unavailable), "deny")
        let once = AgentApproval(runId: "chatcmpl-a", requestId: "p1", command: "c", description: "", choices: ["once", "deny"])
        XCTAssertNil(once.alwaysChoice)
        XCTAssertEqual(once.choice(for: .alwaysAllowed), "once")
        XCTAssertEqual(String(decoding: once.answerBody(choice: "always"), as: UTF8.self), #"{"choice":"deny","request_id":"p1"}"#)
        let always = AgentApproval(runId: "chatcmpl-a", requestId: "p1", command: "c", description: "", choices: ["once", "session", "always", "deny"])
        XCTAssertEqual(always.choice(for: .alwaysAllowed), "always")
    }

    func testTheHarnessAsksTheUserInTelegramAndNeverForChatsStartedByIncomingMessages() throws {
        let harness = try Harness(paths: HarnessPaths(root: folder), secrets: SecretStore(service: "org.telegram.agent-harness.tests.agent-approval.\(getpid())"))
        harness.handlesSignals = false
        var answers: [ActionOutcome] = [.success(Data(#"{"approved":true}"#.utf8)), .success(Data(#"{"approved":true,"always":true}"#.utf8)), .success(Data(#"{"approved":false}"#.utf8))]
        var seen: [[String: Any]] = []
        let lock = NSLock()
        let app = FakeApp(broker: harness.broker) { request in
            lock.lock()
            defer { lock.unlock() }
            seen.append(request.json["params"] as? [String: Any] ?? [:])
            return answers.removeFirst()
        }
        defer { app.stop() }
        app.waitUntilConnected()
        var macAsked = 0
        harness.confirmMacScript = { _ in
            macAsked += 1
            return true
        }
        let approval = AgentApproval(runId: "chatcmpl-a", requestId: "p1", command: "rm -rf /tmp/build", description: "recursive delete", choices: ["once", "session", "always", "deny"])
        XCTAssertEqual(harness.commandApproval(key: "438078-6", approval), "once")
        XCTAssertEqual(harness.commandApproval(key: "438078-6", approval), harness.isLockdown ? "once" : "always")
        XCTAssertEqual(harness.commandApproval(key: "438078-6", approval), "deny")
        XCTAssertEqual(harness.commandApproval(key: "hook-1-5550001", approval), "deny")
        XCTAssertEqual(harness.commandApproval(key: EvalChats.prefix + "000000000000000001", approval), "deny")
        lock.lock()
        XCTAssertEqual(seen.count, 3, "an incoming message's conversation and evaluations never prompt")
        XCTAssertEqual(seen.first?["_account"] as? String, "438078-6")
        XCTAssertTrue((seen.first?["text"] as? String ?? "").contains("rm -rf /tmp/build"))
        XCTAssertTrue((seen.first?["text"] as? String ?? "").contains("recursive delete"))
        lock.unlock()
        XCTAssertEqual(macAsked, 0)
    }
}
