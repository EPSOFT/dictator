import Foundation
import XCTest
@testable import HarnessCore

final class MacAppFixture {
    let proxy: ProxyServer
    let integrations: Integrations
    let app: MacAppPlugin
    var prompts: [MacConfirmation] = []
    var approve = true
    var duringApproval: (() -> Void)?

    init(_ service: MacAppService) {
        let journal = Journal(url: nil)
        app = service.plugin
        integrations = Integrations(url: nil, journal: journal, macAppAuthorized: { $0 == service.plugin && service.permission.access == .granted })
        proxy = ProxyServer(config: .default, llmKey: nil, agentAPIKey: "test", journal: journal, usageURL: nil, integrations: integrations)
        proxy.macMCP = MacMCPServers(url: nil, journal: journal)
        proxy.macApps[app] = MacAppTools(service: service, connection: { [integrations, app] in integrations.macAppConnection(app) }, confirm: { [weak self] prompt in
            guard let self else { return false }
            self.prompts.append(prompt)
            self.duringApproval?()
            return self.approve
        })
        integrations.setMacAppEnabled(app, true)
    }

    func post(_ path: String, _ object: [String: Any]) throws -> [String: Any] {
        let body = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        let response = exchange("POST /harness/\(path) HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)", serve: proxy.serve)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any])
    }

    func catalog() throws -> [[String: Any]] {
        let result = try post("macmcp/list_mac_tools", [:])["result"] as? [String: Any]
        let servers = try XCTUnwrap(result?["servers"] as? [[String: Any]])
        return servers.first { $0["id"] as? String == app.rawValue }?["tools"] as? [[String: Any]] ?? []
    }

    func call(_ name: String, _ args: [String: Any] = [:]) throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: ["server": app.rawValue, "tool": name, "arguments": args])
        return try XCTUnwrap(proxy.tools.call(service: "macmcp", tool: "call_mac_tool", body: body)).body
    }

    func result(_ name: String, _ args: [String: Any] = [:], file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let reply = try call(name, args)
        return try XCTUnwrap(reply["result"] as? [String: Any], "\(reply)", file: file, line: line)
    }

    func verifyCatalog(reads: Set<String>, writes: Set<String>, deletes: Set<String> = [], file: StaticString = #filePath, line: UInt = #line) throws {
        let tools = try catalog()
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), reads.union(writes).union(deletes), file: file, line: line)
        for tool in tools {
            let name = try XCTUnwrap(tool["name"] as? String)
            XCTAssertEqual(tool["annotations"] as? [String: Bool], ["readOnlyHint": reads.contains(name), "destructiveHint": deletes.contains(name)], file: file, line: line)
            XCTAssertEqual(tool["rule"] as? String, reads.contains(name) ? "allow" : "confirm", file: file, line: line)
            XCTAssertTrue(JSONSerialization.isValidJSONObject(try XCTUnwrap(tool["inputSchema"])), file: file, line: line)
        }
    }
}
