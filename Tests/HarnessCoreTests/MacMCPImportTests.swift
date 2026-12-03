@testable import HarnessCore
import XCTest

final class MacMCPImportTests: XCTestCase {
    private func parse(_ text: String) -> MacMCPImport? {
        return try? MacMCPImport.parse(text).get()
    }

    func testPlainCommand() {
        let parsed = parse("xcrun mcpbridge")
        XCTAssertEqual(parsed?.command, "xcrun")
        XCTAssertEqual(parsed?.args, ["mcpbridge"])
        XCTAssertEqual(parsed?.suggestedName, "Xcode")
    }

    func testCommandWithEnvironmentAndPrompt() {
        let parsed = parse("$ API_KEY=abc npx -y @acme/crm-mcp@1.2")
        XCTAssertEqual(parsed?.env, ["API_KEY": "abc"])
        XCTAssertEqual(parsed?.command, "npx")
        XCTAssertEqual(parsed?.args, ["-y", "@acme/crm-mcp@1.2"])
        XCTAssertEqual(parsed?.suggestedName, "crm")
    }

    func testURL() {
        let parsed = parse("https://mcp.linear.app/sse")
        XCTAssertEqual(parsed?.url, "https://mcp.linear.app/sse")
        XCTAssertEqual(parsed?.suggestedName, "linear")
    }

    func testSlashCommandWithCommand() {
        let parsed = parse("/mcp add xcode Xcode xcrun mcpbridge")
        XCTAssertEqual(parsed?.name, "Xcode")
        XCTAssertEqual(parsed?.command, "xcrun")
        XCTAssertEqual(parsed?.args, ["mcpbridge"])
    }

    func testSlashCommandPreset() {
        XCTAssertEqual(parse("/mcp add blender")?.presetId, "blender")
    }

    func testClaudeStdio() {
        let parsed = parse("claude mcp add --transport stdio -s user -e TOKEN=1 xcode -- xcrun mcpbridge --verbose")
        XCTAssertEqual(parsed?.name, "xcode")
        XCTAssertEqual(parsed?.command, "xcrun")
        XCTAssertEqual(parsed?.args, ["mcpbridge", "--verbose"])
        XCTAssertEqual(parsed?.env, ["TOKEN": "1"])
    }

    func testClaudeWithoutSeparatorKeepsCommandFlags() {
        let parsed = parse("claude mcp add files npx -y @modelcontextprotocol/server-filesystem ~/Projects")
        XCTAssertEqual(parsed?.name, "files")
        XCTAssertEqual(parsed?.command, "npx")
        XCTAssertEqual(parsed?.args, ["-y", "@modelcontextprotocol/server-filesystem", "~/Projects"])
    }

    func testClaudeHTTP() {
        let parsed = parse("claude mcp add --transport http notion https://mcp.notion.com/mcp")
        XCTAssertEqual(parsed?.name, "notion")
        XCTAssertEqual(parsed?.url, "https://mcp.notion.com/mcp")
    }

    func testCodexURL() {
        let parsed = parse("codex mcp add figma --url https://mcp.figma.com/mcp")
        XCTAssertEqual(parsed?.name, "figma")
        XCTAssertEqual(parsed?.url, "https://mcp.figma.com/mcp")
    }

    func testClaudeAddJSON() {
        let parsed = parse("claude mcp add-json xcode '{\"type\":\"stdio\",\"command\":\"xcrun\",\"args\":[\"mcpbridge\"]}'")
        XCTAssertEqual(parsed?.name, "xcode")
        XCTAssertEqual(parsed?.command, "xcrun")
        XCTAssertEqual(parsed?.args, ["mcpbridge"])
    }

    func testJSONArgumentArrayKeepsTheExecutablePathAsOneValue() throws {
        let path = "/Applications/Sample Tools/runner"
        func config(_ command: String, args: [String]? = nil) throws -> MacMCPImport {
            var object: [String: Any] = ["command": command]
            if let args { object["args"] = args }
            let json = try JSONSerialization.data(withJSONObject: object)
            return try MacMCPImport.parse(String(decoding: json, as: UTF8.self)).get()
        }

        let empty = try config(path, args: [])
        XCTAssertEqual(empty.command, path)
        XCTAssertTrue(empty.args.isEmpty)
        let nonempty = try config(path, args: ["--example"])
        XCTAssertEqual(nonempty.command, path)
        XCTAssertEqual(nonempty.args, ["--example"])
        let omitted = try config("/Applications/Example/runner")
        XCTAssertEqual(omitted.command, "/Applications/Example/runner")
        XCTAssertTrue(omitted.args.isEmpty)
        XCTAssertEqual(try config("\"\(path)\"").command, path)
        XCTAssertEqual(try config("xcrun mcpbridge").args, ["mcpbridge"])
    }

    func testMCPServersJSON() {
        let parsed = parse("""
        {
          "mcpServers": {
            "xcode": { "command": "xcrun", "args": ["mcpbridge"], "env": { "DEBUG": "1" } }
          }
        }
        """)
        XCTAssertEqual(parsed?.name, "xcode")
        XCTAssertEqual(parsed?.command, "xcrun")
        XCTAssertEqual(parsed?.args, ["mcpbridge"])
        XCTAssertEqual(parsed?.env, ["DEBUG": "1"])
    }

    func testVSCodeServersAndFragment() {
        XCTAssertEqual(parse("{\"servers\": {\"linear\": {\"type\": \"http\", \"url\": \"https://mcp.linear.app/mcp\"}}}")?.url, "https://mcp.linear.app/mcp")
        let fragment = parse("\"xcode\": { \"command\": \"xcrun mcpbridge\" },")
        XCTAssertEqual(fragment?.name, "xcode")
        XCTAssertEqual(fragment?.command, "xcrun")
        XCTAssertEqual(fragment?.args, ["mcpbridge"])
    }

    func testPasteValidatesAddressesAndPreservesQuotedArguments() throws {
        for text in ["http://example.com/mcp", "https://", "ftp://example.com/mcp", "https://example.com:99999/mcp",
                     #"{"url":"http://example.com/mcp"}"#, "codex mcp add test --url http://example.com"] {
            XCTAssertThrowsError(try MacMCPImport.parse(text).get(), text) { error in
                XCTAssertTrue(String(describing: error).contains("HTTPS"), text)
            }
        }
        XCTAssertEqual(parse("http://127.0.0.1:28000/mcp")?.url, "http://127.0.0.1:28000/mcp")
        let parsed = try MacMCPImport.parse(#""/Applications/My Server" file\ name "say \"hi\"" ''"#).get()
        XCTAssertEqual(parsed.command, "/Applications/My Server")
        XCTAssertEqual(parsed.args, ["file name", #"say "hi""#, ""])
        XCTAssertThrowsError(try MacMCPImport.parse(#"node "unfinished"#).get()) { error in
            XCTAssertTrue(String(describing: error).contains("unfinished quote"))
        }
    }

    func testDiscoveryFollowsPagesAndReportsInvalidReplies() throws {
        var cursors: [String?] = []
        let tools = try MCPResults.listTools { params in
            let cursor = params["cursor"] as? String
            cursors.append(cursor)
            if cursor == nil {
                return ["tools": [["name": "read"]], "nextCursor": "next"]
            }
            return ["tools": [["name": "write"]]]
        }
        XCTAssertEqual(cursors, [nil, "next"])
        XCTAssertEqual(tools.map(\.name), ["read", "write"])
        for result: [String: Any] in [[:], ["tools": [["description": "unnamed"]]], ["tools": [], "nextCursor": 3], ["tools": [["name": "same"], ["name": "same"]]]] {
            XCTAssertThrowsError(try MCPResults.listTools { _ in result }) { error in
                XCTAssertTrue(String(describing: error).contains("tools/list"))
            }
        }
        XCTAssertThrowsError(try MCPResults.listTools { _ in ["tools": [], "nextCursor": "again"] })
    }

    func testRejectsGarbage() {
        XCTAssertThrowsError(try MacMCPImport.parse("{\"foo\": 1}").get())
        XCTAssertThrowsError(try MacMCPImport.parse("/mcp remove xcode").get())
        XCTAssertThrowsError(try MacMCPImport.parse("  ").get())
    }
}
