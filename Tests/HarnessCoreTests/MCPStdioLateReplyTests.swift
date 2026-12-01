import XCTest
@testable import HarnessCore

final class MCPStdioLateReplyTests: XCTestCase {
    static let server = """
    import json, sys, time
    for line in sys.stdin:
        message = json.loads(line)
        if "id" not in message:
            continue
        method, params = message.get("method"), message.get("params", {})
        if method == "initialize":
            result = {"protocolVersion": params.get("protocolVersion"), "capabilities": {"tools": {}}, "serverInfo": {"name": "slow", "version": "1"}}
        elif method == "tools/call" and params.get("name") == "slow":
            time.sleep(1)
            result = {"content": [{"type": "text", "text": "x" * 100000}]}
        elif method == "tools/call" and params.get("name") == "progress":
            print("service ready", flush=True)
            progress = {"progressToken": params["_meta"]["progressToken"], "progress": 1, "total": 2, "message": "Fixture progress"}
            encoded = json.dumps({"jsonrpc": "2.0", "method": "notifications/progress", "params": progress})
            print(encoded[:20], end="", flush=True)
            time.sleep(0.05)
            print(encoded[20:], flush=True)
            result = {"content": [{"type": "text", "text": "complete"}]}
        else:
            result = {"content": [{"type": "text", "text": "fast"}]}
        print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}), flush=True)
    """

    func testRepliesToTimedOutRequestsAreNotKept() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-late-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = root.appendingPathComponent("slow_server.py")
        try MCPStdioLateReplyTests.server.write(to: script, atomically: true, encoding: .utf8)
        let client = MCPStdioClient(command: "python3", args: [script.path], environment: ProcessInfo.processInfo.environment)
        defer { client.stop() }
        try client.start(timeout: 20)
        for _ in 0 ..< 3 {
            XCTAssertThrowsError(try client.call(tool: "slow", arguments: [:], timeout: 0.1))
        }
        XCTAssertEqual(try client.call(tool: "echo", arguments: [:], timeout: 20).text, "fast")
        XCTAssertEqual(client.storedResponses, 0)
    }

    func testFragmentedProgressAndRepliesStillArriveAfterAnUnstructuredLine() throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-progress-\(UUID().uuidString).py")
        try Self.server.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        let client = MCPStdioClient(command: "python3", args: [script.path], environment: ProcessInfo.processInfo.environment)
        defer { client.stop() }
        try client.start(timeout: 20)
        let progress = expectation(description: "progress arrives")
        let result = try MCPProgress.with({ update in
            XCTAssertEqual(update.text, "Fixture progress")
            XCTAssertEqual(update.fraction, 0.5)
            progress.fulfill()
        }) {
            try client.call(tool: "progress", arguments: [:], timeout: 20)
        }
        wait(for: [progress], timeout: 5)
        XCTAssertEqual(result.text, "complete")
    }
}
