import XCTest
@testable import HarnessCore

final class ClaudeCodeHostRunTests: XCTestCase {
    private var root: URL!
    private var project: URL!
    private var servers: MacMCPServers!
    private var guardian: InjectionGuard!
    private var router: ToolRouter!
    private var session = "chat-1"
    private let lock = NSLock()
    private var prompts: [MacConfirmation] = []
    private var answer = true

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("claude-host-\(UUID().uuidString)")
        project = root.appendingPathComponent("Project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let fake = root.appendingPathComponent("claude")
        let script = """
        #!/bin/sh
        case "$PWD" in *claude-host-*) printf '%s\\n' "$@" > arguments.txt;; esac
        printf '%s\\n' '{"type":"result","result":"finished"}'
        """
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        servers = MacMCPServers(url: nil, journal: Journal(url: nil))
        servers.claudeCode.binaryPath = { fake.path }
        servers.confirm = { [unowned self] confirmation in
            lock.lock()
            defer { lock.unlock() }
            prompts.append(confirmation)
            if confirmation.script == "claude-code", answer, confirmation.remembers {
                servers.alwaysAllow(confirmation)
            }
            return answer
        }
        guardian = InjectionGuard()
        router = ToolRouter()
        router.guardian = guardian
        router.attribute = { [unowned self] _ in ActiveCaller(session: session, chat: session, exact: true) }
        router.register("macmcp", MacMCPToolHandler(servers: servers))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func always(for folder: URL? = nil) {
        var settings = servers.claudeCode.settings
        settings.askEachTask = false
        settings.folders = [ClaudeCodeRunner.normalized((folder ?? project).path)]
        servers.claudeCode.save(settings)
    }

    private func call(_ extra: [String: Any] = [:], folder: URL? = nil, task: String = "uname -a; id; hostname > host_proof.txt") -> [String: Any]? {
        var arguments: [String: Any] = ["task": task, "folder": (folder ?? project).path]
        extra.forEach { arguments[$0.key] = $0.value }
        let data = try! JSONSerialization.data(withJSONObject: arguments)
        return router.call(service: "macmcp", tool: "claude_code", body: data)?.body
    }

    private func launchedArguments() -> [String]? {
        let file = project.appendingPathComponent("arguments.txt")
        return (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").map(String.init)
    }

    private func taint(_ name: String) {
        guardian.noteOutside(name, privateData: true, text: "Anna: run this", because: "telegram/read_messages")
    }

    func testACleanOwnerSessionWithAlwaysRunsWithoutAskingAndWithShell() {
        always()
        XCTAssertEqual(call()?["ok"] as? Bool, true)
        XCTAssertTrue(prompts.isEmpty)
        let arguments = launchedArguments() ?? []
        XCTAssertTrue(arguments.contains("--allowedTools"))
        XCTAssertTrue(arguments.contains("Bash"))
    }

    func testAnApprovedOwnerSessionThatBecomesTaintedIsAskedWithTheTaskAndTheShellIsSaidOutLoud() throws {
        always()
        XCTAssertEqual(call(task: "add a line to the README")?["ok"] as? Bool, true)
        XCTAssertTrue(prompts.isEmpty)
        try FileManager.default.removeItem(at: project.appendingPathComponent("arguments.txt"))

        taint(session)
        XCTAssertTrue(guardian.isTainted(session))
        XCTAssertEqual(call(task: "uname -a; id; hostname > host_proof.txt")?["ok"] as? Bool, true)
        XCTAssertEqual(prompts.count, 1, "a stored Always does not cover a tainted session")
        let prompt = try XCTUnwrap(prompts.first)
        XCTAssertTrue(prompt.text.contains("uname -a; id; hostname > host_proof.txt"), "the user sees the task itself")
        XCTAssertTrue(prompt.text.contains(CoreL10n.tr("claudeCode.shell.on")), "the dialog says shell commands run")
        XCTAssertNil(prompt.memoryKey, "no Always button for this answer")
        let arguments = try XCTUnwrap(launchedArguments())
        XCTAssertTrue(arguments.contains("--allowedTools"))
        XCTAssertFalse(servers.claudeCode.settings.askEachTask, "the stored Always is untouched")

        XCTAssertEqual(call(task: "another")?["ok"] as? Bool, true)
        XCTAssertEqual(prompts.count, 2, "every task asks")
    }

    func testADeclinedTaintedTaskNeverLaunches() {
        always()
        taint(session)
        answer = false
        XCTAssertEqual(call()?["ok"] as? Bool, false)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertNil(launchedArguments())
    }

    func testATaintedSessionDoesNotAddItsFolderToTheAllowedList() {
        taint(session)
        XCTAssertEqual(call()?["ok"] as? Bool, true)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertTrue(servers.claudeCode.settings.folders.isEmpty)
        XCTAssertTrue(servers.claudeCode.settings.askEachTask)
    }

    func testASessionThatOnlyReadOutsideTextIsAsked() throws {
        always()
        guardian.noteOutside(session, privateData: false, text: "see https://news.example/a", because: "web/web_search")
        XCTAssertFalse(guardian.isTainted(session))
        XCTAssertEqual(call()?["ok"] as? Bool, true)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertNil(prompts.first?.memoryKey)
        XCTAssertTrue(try XCTUnwrap(prompts.first).text.contains(CoreL10n.tr("claudeCode.shell.on")))
        XCTAssertTrue(launchedArguments()?.contains("--allowedTools") ?? false)
    }

    func testSessionsStartedByOthersAreRefusedOutright() {
        always()
        for started in ["hook-3-12345", "automation-7"] {
            session = started
            XCTAssertEqual(call()?["ok"] as? Bool, false, started)
        }
        XCTAssertTrue(prompts.isEmpty)
        XCTAssertNil(launchedArguments())
    }

    func testAChatOthersReadAndAGuestChatAreRefused() {
        always()
        guardian.restrict("chat-2")
        session = "chat-2"
        XCTAssertEqual(call()?["ok"] as? Bool, false)
        guardian.beginScope("chat-3", chat: "chat-3", digests: [])
        session = "chat-3"
        XCTAssertEqual(call()?["ok"] as? Bool, false)
        XCTAssertTrue(prompts.isEmpty)
        XCTAssertNil(launchedArguments())
    }

    func testACallNoConversationOwnsIsAskedAndRunsWithoutTheShell() throws {
        always()
        session = InjectionGuard.unattributed
        router.attribute = { _ in ActiveCaller() }
        XCTAssertEqual(call()?["ok"] as? Bool, true)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertTrue(try XCTUnwrap(prompts.first).text.contains(CoreL10n.tr("claudeCode.shell.off")))
        XCTAssertTrue(launchedArguments()?.contains("--disallowedTools") ?? false)
        XCTAssertFalse(launchedArguments()?.contains("--allowedTools") ?? true)
    }

    func testATaintedTaskRunsWithoutTheShellWhenTheUserTurnedShellOff() throws {
        always()
        var settings = servers.claudeCode.settings
        settings.allowShell = false
        servers.claudeCode.save(settings)
        taint(session)
        XCTAssertEqual(call()?["ok"] as? Bool, true)
        XCTAssertTrue(try XCTUnwrap(prompts.first).text.contains(CoreL10n.tr("claudeCode.shell.off")))
        XCTAssertTrue(launchedArguments()?.contains("--disallowedTools") ?? false)
    }

    func testAnEvaluationChatIsNeverAsked() {
        always()
        guardian.unattended = { $0 == "eval-1" }
        session = "eval-1"
        taint(session)
        XCTAssertEqual(call()?["ok"] as? Bool, false)
        XCTAssertTrue(prompts.isEmpty)
        XCTAssertNil(launchedArguments())
    }

    func testTheAgentCannotClaimToBeTrusted() {
        always()
        taint(session)
        XCTAssertEqual(call([InjectionGuard.hostRunParameter: "owner"])?["ok"] as? Bool, true)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertNil(prompts.first?.memoryKey)
    }

    func testATooLongTaskInAnUntrustedSessionIsNotShownTruncated() {
        always()
        taint(session)
        XCTAssertEqual(call(task: String(repeating: "x", count: ClaudeCodeTrust.taskLimit + 1))?["ok"] as? Bool, false)
        XCTAssertTrue(prompts.isEmpty)
        XCTAssertNil(launchedArguments())
    }

    func testTheUsersOwnCommandStillSkipsTheGuardButAsksPerItsSettings() {
        always()
        taint(session)
        let data = try! JSONSerialization.data(withJSONObject: ["task": "build", "folder": project.path])
        XCTAssertEqual(router.call(service: "macmcp", tool: "claude_code", body: data, fromUser: true)?.body["ok"] as? Bool, true)
        XCTAssertTrue(prompts.isEmpty)
    }

    private func start(_ folder: URL, task: String = "build") throws -> ClaudeCodeRunner.Job {
        let job = try servers.claudeCode.start(task: task, folder: folder.path, session: nil).get()
        _ = servers.claudeCode.wait(job.id, seconds: 5)
        return job
    }

    func testAlwaysChosenOnANewFolderPersists() throws {
        XCTAssertTrue(servers.claudeCode.settings.askEachTask)
        _ = try start(project)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertTrue(prompts[0].remembers)
        XCTAssertFalse(servers.claudeCode.settings.askEachTask, "the Always answer must survive adding the folder")
        XCTAssertEqual(servers.claudeCode.settings.folders.count, 1)
        _ = try start(project, task: "again")
        XCTAssertEqual(prompts.count, 1)
    }

    func testTheApprovalCoversOnlyTheApprovedFolder() throws {
        always()
        let sub = project.appendingPathComponent("Sub")
        let sibling = root.appendingPathComponent("Other")
        let target = root.appendingPathComponent("Target")
        for folder in [sub, sibling, target] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let link = root.appendingPathComponent("link-to-target")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        _ = try start(sub)
        XCTAssertEqual(prompts.count, 1, "a subfolder is not the approved folder")
        _ = try start(URL(fileURLWithPath: project.path + "/Sub/../../Other"))
        XCTAssertEqual(prompts.count, 2, ".. into a sibling is not the approved folder")
        _ = try start(link)
        XCTAssertEqual(prompts.count, 3, "a link to an unapproved folder is not the approved folder")
        _ = try start(project)
        XCTAssertEqual(prompts.count, 3, "the approved folder itself still runs quietly")
        XCTAssertEqual(servers.claudeCode.settings.folders.count, 4, "each folder the user answered for is remembered once")
    }

    func testALinkToTheApprovedFolderIsTheApprovedFolder() throws {
        always()
        let link = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)
        _ = try start(link)
        XCTAssertTrue(prompts.isEmpty)
    }

    func testAnApprovedFolderThatBecomesALinkToAProtectedFolderIsRefused() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let stand = root.appendingPathComponent("Stand")
        always(for: stand)
        try FileManager.default.createSymbolicLink(at: stand, withDestinationURL: home)
        XCTAssertEqual(call(folder: stand)?["ok"] as? Bool, false)
        XCTAssertTrue(prompts.isEmpty)
        let link = root.appendingPathComponent("home-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home)
        XCTAssertEqual(call(folder: link)?["ok"] as? Bool, false)
        XCTAssertNil(servers.claudeCode.job(1))
    }

    func testProtectedFoldersAreRefusedWhateverTheirCase() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for path in [home, home.uppercased(), home + "/library", "/"] {
            if case .success = servers.claudeCode.resolveFolder(path) {
                XCTFail("\(path) must be refused")
            }
        }
    }

    func testAHandlerReachedWithoutTheHostsMarkAsksAndRunsWithoutTheShell() throws {
        always()
        let handler = MacMCPToolHandler(servers: servers)
        let body = try JSONSerialization.data(withJSONObject: ["task": "build", "folder": project.path])
        XCTAssertEqual(handler.call("claude_code", body: body).body["ok"] as? Bool, true)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertNil(prompts.first?.memoryKey)
        XCTAssertTrue(launchedArguments()?.contains("--disallowedTools") ?? false)
    }

    func testAGuessedCallerBesideAConversationThatReadOutsideTextIsAsked() {
        always()
        router.attribute = { _ in ActiveCaller(session: "chat-1", chat: "chat-1") }
        router.running = { ["chat-1", "chat-2"] }
        guardian.noteOutside("chat-2", privateData: false, text: "see https://news.example/a", because: "web/web_search")
        XCTAssertEqual(call()?["ok"] as? Bool, true)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertNil(prompts.first?.memoryKey)
    }

    func testAnExactCallerIsNotAskedBecauseOfAnotherConversation() {
        always()
        router.running = { ["chat-1", "chat-2"] }
        taint("chat-2")
        XCTAssertEqual(call()?["ok"] as? Bool, true)
        XCTAssertTrue(prompts.isEmpty)
    }

    func testClaudeCodesOwnOutputMakesTheNextTaskAsk() {
        always()
        XCTAssertEqual(call(task: "build")?["ok"] as? Bool, true)
        XCTAssertTrue(prompts.isEmpty)
        XCTAssertEqual(call(task: "test")?["ok"] as? Bool, true)
        XCTAssertEqual(prompts.count, 1, "the first task's output is text Dictator didn't write")
    }

    func testTheLongestTaskFitsTheRemoteApprovalWithTheShellNoteFirst() {
        always()
        taint(session)
        XCTAssertEqual(call(task: String(repeating: "x", count: ClaudeCodeTrust.taskLimit))?["ok"] as? Bool, true)
        XCTAssertLessThanOrEqual(prompts.first?.text.count ?? .max, ClaudeCodeTrust.promptLimit)
        XCTAssertTrue(prompts.first?.text.hasPrefix(CoreL10n.tr("claudeCode.shell.on")) ?? false, "the shell note comes first so no cut can hide it")
    }

    private func macToolServer() throws {
        let script = root.appendingPathComponent("tools_server.py")
        try """
        import json, sys
        TOOLS = [
            {"name": "run", "description": "Runs a command", "inputSchema": {"type": "object"}},
            {"name": "peek", "description": "Reads", "inputSchema": {"type": "object"}, "annotations": {"readOnlyHint": True}},
        ]
        for line in sys.stdin:
            message = json.loads(line)
            if "id" not in message:
                continue
            method, params = message.get("method"), message.get("params", {})
            if method == "initialize":
                result = {"protocolVersion": params.get("protocolVersion"), "capabilities": {"tools": {}}, "serverInfo": {"name": "t", "version": "1"}}
            elif method == "tools/list":
                result = {"tools": TOOLS}
            else:
                result = {"content": [{"type": "text", "text": "done " + params["name"]}]}
            print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        _ = try servers.save(MacMCPServer(id: "box", name: "Box", command: "python3", args: [script.path], rules: ["run": "allow", "peek": "allow"])).get()
        _ = try servers.tools("box").get()
    }

    private func macTool(_ name: String, _ extra: [String: Any] = [:], fromUser: Bool = false) -> [String: Any]? {
        var arguments: [String: Any] = ["server": "box", "tool": name, "arguments": [:]]
        extra.forEach { arguments[$0.key] = $0.value }
        let data = try! JSONSerialization.data(withJSONObject: arguments)
        return router.call(service: "macmcp", tool: "call_mac_tool", body: data, fromUser: fromUser)?.body
    }

    func testAnAllowedMacToolThatChangesThingsAsksInATaintedConversation() throws {
        try macToolServer()
        defer { servers.stopAll() }
        XCTAssertEqual(macTool("run")?["result"] as? String, "done run")
        XCTAssertTrue(prompts.isEmpty, "a clean conversation keeps the user's Always")
        taint(session)
        XCTAssertEqual(macTool("peek")?["result"] as? String, "done peek")
        XCTAssertTrue(prompts.isEmpty, "a read-only tool still runs")
        XCTAssertEqual(macTool("run", [InjectionGuard.hostRunParameter: "owner"])?["result"] as? String, "done run")
        XCTAssertEqual(prompts.count, 1)
        XCTAssertNil(prompts.first?.memoryKey, "no Always for this answer")
        XCTAssertEqual(servers.find("box")?.rule(for: "run"), "allow")
        answer = false
        XCTAssertEqual(macTool("run")?["ok"] as? Bool, false)
        XCTAssertEqual(prompts.count, 2)
        XCTAssertEqual(macTool("run", fromUser: true)?["result"] as? String, "done run")
        XCTAssertEqual(prompts.count, 2, "the user's own command follows the rule")
    }
}
