import XCTest
@testable import HarnessCore

final class MacToolNeverRuleTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mac-tool-never-\(UUID().uuidString)/AgentHarness", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    private func filesServer() -> MacMCPServer {
        return MacMCPServer(id: "files", name: "Files", command: "npx", args: ["-y", "@modelcontextprotocol/server-filesystem", "~/Documents/Agent"])
    }

    private func prompt(_ tool: String) -> MacConfirmation {
        return MacConfirmation(script: "mcp:files.\(tool)", title: "Files: \(tool)", text: "{}")
    }

    func testNeverOnAToolPromptIsTheToolsNeverRuleAndTheRefusalSaysWhereToChangeIt() throws {
        let url = folder.appendingPathComponent("mcp.json")
        let store = MacMCPServers(url: url, journal: Journal(url: nil))
        var asked: [MacConfirmation] = []
        store.confirm = { confirmation in
            asked.append(confirmation)
            return true
        }
        _ = try store.save(filesServer()).get()

        XCTAssertTrue(store.neverAllow(prompt("write_file")))
        XCTAssertEqual(store.find("files")?.rule(for: "write_file"), "deny")
        XCTAssertEqual(store.find("files")?.rule(for: "read_file"), "confirm", "only the tool that was answered changes")
        XCTAssertEqual(MacMCPServers(url: url, journal: Journal(url: nil)).find("files")?.rule(for: "write_file"), "deny", "the rule is saved where Plugins shows it")

        guard case let .failure(error) = store.call(server: "files", tool: "write_file", arguments: ["path": "/tmp/x", "content": "hi"]) else {
            return XCTFail("a tool set to Never must be refused")
        }
        XCTAssertTrue(asked.isEmpty, "Never is refused without a prompt")
        XCTAssertTrue(error.message.contains("set to Never"))
        XCTAssertTrue(error.message.contains("Dictator → Plugins → Files"), "the agent can tell the user where to change it")

        XCTAssertTrue(store.alwaysAllow(prompt("write_file")))
        XCTAssertEqual(store.find("files")?.rule(for: "write_file"), "allow")
        XCTAssertFalse(store.neverAllow(MacConfirmation(script: "claude-code", title: "Run a Claude Code task?", text: "")), "only Mac tool prompts become tool rules")
        XCTAssertFalse(store.neverAllow(MacConfirmation(script: "mcp:nobody.write_file", title: "x", text: "")))
    }

    func testHarnessKeepsNeverForMacToolsInPluginsAndMovesEarlierAnswersThere() throws {
        let paths = HarnessPaths(root: folder)
        let setup = MacMCPServers(url: folder.appendingPathComponent("mcp.json"), journal: Journal(url: nil))
        _ = try setup.save(filesServer()).get()
        let earlier = RememberedAnswers(url: folder.appendingPathComponent("remembered-answers.json"), journal: nil)
        let claude = MacConfirmation(script: "claude-code", title: "Run a Claude Code task?", text: "")
        earlier.remember(prompt("write_file"), allowed: false)
        earlier.remember(prompt("move_file"), allowed: true)
        earlier.remember(claude, allowed: false)

        let harness = try Harness(paths: paths, secrets: SecretStore(service: "org.telegram.agent-harness.tests.mac-tool-never.\(getpid())"))
        harness.handlesSignals = false

        XCTAssertEqual(harness.macMCP.find("files")?.rule(for: "write_file"), "deny", "an earlier Never for a Mac tool now shows in Plugins")
        XCTAssertNil(harness.rememberedAnswers.answer(for: prompt("write_file")), "and no longer hides under Remembered answers")
        XCTAssertEqual(harness.rememberedAnswers.answer(for: prompt("move_file")), true, "remembered allows stay as they were")
        XCTAssertEqual(harness.rememberedAnswers.answer(for: claude), false, "answers that aren't Mac tool rules stay remembered")

        harness.rememberAnswer(prompt("edit_file"), allowed: false)
        XCTAssertEqual(harness.macMCP.find("files")?.rule(for: "edit_file"), "deny")
        XCTAssertNil(harness.rememberedAnswers.answer(for: prompt("edit_file")))
        harness.rememberAnswer(prompt("create_directory"), allowed: true)
        XCTAssertEqual(harness.macMCP.find("files")?.rule(for: "create_directory"), "allow")
        let internet = MacConfirmation(script: "vm-internet", title: "Turn on internet in the VM?", text: "")
        harness.rememberAnswer(internet, allowed: false)
        XCTAssertEqual(harness.rememberedAnswers.answer(for: internet), false)
    }
}
