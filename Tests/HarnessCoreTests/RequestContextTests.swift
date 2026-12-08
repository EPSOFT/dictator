import Foundation
import XCTest
@testable import HarnessCore

final class RequestContextTests: XCTestCase {
    func testGuestRequestProjection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["__init__.py", "history_markers.py", "history-marker.regex"] {
            let file = try XCTUnwrap(GuestFiles.file(named: "harness-context/" + name, config: .default))
            try file.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let transcript = (1...20).map { ChatTurn(role: $0.isMultiple(of: 2) ? "assistant" : "user", text: "Turn \($0)\n]\n\n" + String(repeating: "旅", count: 1000)) }
        var small = HarnessConfig.default
        small.customProviders = [CustomLLMEndpoint(id: "custom-1", name: "Test", baseURL: "http://localhost", model: "test", hasKey: false, contextLength: 65_536)]
        small.provider = "custom-1"
        let fixture: [String: Any] = [
            "smallBootstrap": GuestScripts.bootstrap(config: small, agentAPIKey: ""),
            "seed": try XCTUnwrap(AgentLink.seed(transcript)),
            "soul": GuestFiles.soul(config: .default),
            "handbook": GuestFiles.handbook(config: .default),
            "skills": GuestSkills.skills,
            "defer": GuestScripts.deferredTools,
            "services": Dictionary(uniqueKeysWithValues: ToolCatalog.services.map { ($0.id, $0.json) })
        ]
        try JSONSerialization.data(withJSONObject: fixture, options: [.sortedKeys]).write(to: root.appendingPathComponent("guest.json"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [ProcessInfo.processInfo.environment["REQUEST_REPLAY_PYTHON"] ?? "python3", "-B", scripts.appendingPathComponent("request_context_test.py").path, root.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let replay = root.appendingPathComponent("replay.json")
        if FileManager.default.fileExists(atPath: replay.path) {
            let cases = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: replay)) as? [String: [[String: Any]]])
            for name in cases.keys.sorted() {
                let sizes = try cases[name]!.map { chat in
                    var projected = chat
                    if name.hasSuffix("after") {
                        if let extra = projected.removeValue(forKey: "extra_body") as? [String: Any] {
                            projected.merge(extra) { _, local in local }
                        }
                        LLMRequestJSON.project(&projected)
                    }
                    var frame = ResponsesBridge.request(fromChat: projected)
                    frame["type"] = "response.create"
                    if name == "game after" {
                        let namespaces = try XCTUnwrap(frame["tools"] as? [[String: Any]])
                        let functions = namespaces.flatMap { $0["tools"] as? [[String: Any]] ?? [] }
                        let names = Set(functions.compactMap { $0["name"] as? String })
                        let instructions = try XCTUnwrap(frame["instructions"] as? String)
                        for tool in ["widget_docs", "check_widget", "preview_widget", "send_widget"] {
                            XCTAssertTrue(names.contains("mcp__widgets__\(tool)"))
                            XCTAssertTrue(instructions.contains("mcp__widgets__\(tool)"))
                        }
                        XCTAssertTrue(instructions.contains("better seen than read, including games"))
                        XCTAssertTrue(instructions.contains("example beacon"))
                        XCTAssertFalse(names.contains("mcp__widgets__send_file"))
                    }
                    if name.hasSuffix("before") {
                        return try JSONSerialization.data(withJSONObject: frame, options: [.sortedKeys]).count
                    }
                    return try LLMRequestJSON.encode(frame, historyKey: "input").count
                }
                print("Request replay \(name) bytes \(sizes), total \(sizes.reduce(0, +))")
                if name.hasSuffix("after") {
                    XCTAssertLessThan(try XCTUnwrap(sizes.first), 60_000)
                }
            }
        }
    }

    func testInstructionsAndSchemasPrecedeHistoryOnBothTransports() throws {
        let messages = [["role": "system", "content": "rules"], ["role": "user", "content": "first"]]
        let chat: [String: Any] = ["messages": messages, "tools": [["type": "function", "function": ["name": "read"]]], "model": "m"]
        for (request, field) in [(chat, "messages"), (ResponsesBridge.request(fromChat: chat), "input")] {
            let wire = try LLMRequestJSON.encode(request, historyKey: field)
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: wire) as? NSDictionary)
            XCTAssertEqual(object, request as NSDictionary)
            let text = String(decoding: wire, as: UTF8.self)
            let split = try XCTUnwrap(text.range(of: ",\"\(field)\":"))
            var next = request
            next[field] = [["role": "user", "content": "different"]]
            XCTAssertTrue(String(decoding: try LLMRequestJSON.encode(next, historyKey: field), as: UTF8.self).hasPrefix(text[..<split.upperBound]))
            XCTAssertTrue(text[..<split.lowerBound].contains("\"tools\""))
        }
    }

    func testOriginalResultsStayAvailableLocallyAndPrivateFieldsStayLocal() throws {
        let original = String(repeating: "data", count: 700)
        func group(_ id: String) -> [[String: Any]] {
            let call: [String: Any] = ["id": id, "function": ["name": "read_file", "arguments": "{}"]]
            return [["role": "assistant", "tool_calls": [call]], ["role": "tool", "content": original, "tool_call_id": id]]
        }
        let rows = [["role": "user", "content": "read"]] + group("a") + group("b") + group("c")
        let chat: [String: Any] = ["messages": rows, "dictator_fold_batches": [[1, 2, "restore group a"]], "tools": [["type": "function", "function": ["name": "tool_search"]]]]
        let raw = try JSONSerialization.data(withJSONObject: chat)
        XCTAssertEqual(ToolLearning.parse(raw)?.calls.count, 3)
        let policy = LLMPolicy(defaultModel: "m", allowedModels: [], maxTokens: 100)
        guard case let .forward(_, body, _) = policy.decide(path: "/llm/v1/chat/completions", method: "POST", body: raw) else {
            return XCTFail("expected a completion request")
        }
        let wire = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertNil(wire["dictator_fold_batches"])
        let messages = try XCTUnwrap(wire["messages"] as? [[String: Any]])
        XCTAssertNil(messages[1]["content"])
        XCTAssertEqual(messages[2]["role"] as? String, "tool")
        XCTAssertEqual(messages[2]["tool_call_id"] as? String, "a")
        XCTAssertEqual(messages[2]["content"] as? String, "restore group a")
        XCTAssertEqual(messages.count, rows.count)
        var auxiliary: [String: Any] = ["messages": rows]
        LLMRequestJSON.project(&auxiliary)
        let compact = try XCTUnwrap(auxiliary["messages"] as? [[String: Any]])
        XCTAssertEqual(compact[2]["content"] as? String, original)
        XCTAssertTrue(try XCTUnwrap(compact[4]["content"] as? String).contains("call_id a"))
        XCTAssertEqual(compact[6]["content"] as? String, original)
    }

    func testFoldedBatchKeepsTheReasoningEcho() throws {
        let call: [String: Any] = ["id": "a", "function": ["name": "read_file", "arguments": "{}"]]
        let rows: [[String: Any]] = [
            ["role": "user", "content": "read"],
            ["role": "assistant", "tool_calls": [call], "reasoning_content": String(repeating: "t", count: 900)],
            ["role": "tool", "content": "data", "tool_call_id": "a"],
            ["role": "assistant", "content": "done"]
        ]
        var request: [String: Any] = ["messages": rows, "dictator_fold_batches": [[1, 2, "restore group a"]]]
        LLMRequestJSON.project(&request)
        let messages = try XCTUnwrap(request["messages"] as? [[String: Any]])
        XCTAssertEqual(messages[1]["reasoning_content"] as? String, " ")
        XCTAssertNil(messages[1]["reasoning"])
        XCTAssertEqual(messages[2]["content"] as? String, "restore group a")
    }

    func testHistoryReceipt() {
        let handler = HarnessToolHandler(controls: HarnessControls(), journal: Journal(url: nil))
        let ref = "1234567890abcdef1234"
        let arguments = Data("{\"ref\":\"\(ref)\"}".utf8)
        let guardian = InjectionGuard()
        guardian.restrict("dm")
        XCTAssertNotNil(guardian.check(session: "dm", chat: nil, service: "harness", tool: "expand_history", body: arguments))
        let reply = handler.call("expand_history", body: arguments)
        XCTAssertEqual(reply.body["result"] as? String, "dictator-history:" + ref)
        XCTAssertEqual(handler.call("expand_history", body: Data("{}".utf8)).body["ok"] as? Bool, false)
    }

    func testOnlyDeliveredMemoriesCountAsShown() throws {
        let memory = UserMemory(url: nil, journal: Journal(url: nil))
        let oversized = "- " + String(repeating: "🧳", count: 500)
        let facts = [oversized, "- first", "- second", "- third", "- fourth"]
        let context = memory.context(for: "which trips did I plan", chat: "trip", includeMemories: true, deep: { _ in facts })
        XCTAssertTrue(try XCTUnwrap(context).contains("- third"))
        XCTAssertFalse(try XCTUnwrap(context).contains("- fourth"))
        XCTAssertGreaterThan(UserMemory.inertLine(oversized).utf8.count + 1, 1200, "even capped, the long line is over the budget")
        XCTAssertFalse(try XCTUnwrap(context).contains("🧳"))
        let next = memory.context(for: "which other trips did I plan", chat: "trip", includeMemories: true, deep: { _ in facts })
        XCTAssertTrue(try XCTUnwrap(next).contains("- fourth"))
        XCTAssertFalse(try XCTUnwrap(next).contains("🧳"))
    }
}
