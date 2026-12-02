import Foundation
import XCTest
@testable import HarnessCore

final class ToolLearningResetTests: XCTestCase {
    private func body(for request: String) throws -> Data {
        return try JSONSerialization.data(withJSONObject: [
            "messages": [
                ["role": "user", "content": request],
                ["role": "assistant", "tool_calls": [
                    ["id": "sample", "function": [
                        "name": "tool_call",
                        "arguments": #"{"name":"mcp_tasks_set_timer","arguments":{"seconds":10}}"#
                    ]]
                ]],
                ["role": "tool", "tool_call_id": "sample", "content": #"{"ok":true,"result":[]}"#]
            ]
        ])
    }

    private func server(_ learning: ToolLearning, in root: URL) -> ClientServer {
        let server = ClientServer(socketURL: root.appendingPathComponent("unused.sock"), hooks: ClientHooks(link: { nil }, status: { [:] }), journal: Journal(url: nil))
        server.toolLearning = learning
        return server
    }

    func testResetClearsSavedAndPendingShortcutsAndKeepsLearningPreference() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let recipesURL = root.appendingPathComponent("recipes.json")
        let learningURL = root.appendingPathComponent("tool-learning.json")
        let recipes = TurnRecipes(url: recipesURL)
        let learning = ToolLearning(url: learningURL, recipes: recipes, catalog: [:])
        let request = "timer for 10 sec"
        let chat = "fixture"
        recipes.note(body: try body(for: request))
        recipes.learn(chat: chat, request: request)
        XCTAssertNotNil(learning.hint(for: request, chat: chat))
        XCTAssertEqual(TurnRecipes(url: recipesURL).all.count, 1)
        let waiting = "timer for the sample review"
        recipes.note(body: try body(for: waiting))
        learning.isEnabled = false

        XCTAssertEqual(server(learning, in: root).command("/tools learned reset"), CoreL10n.tr("command.general.erased.what.the.agent.learned.about.its"))
        XCTAssertFalse(learning.isEnabled)
        XCTAssertFalse(ToolLearning(url: learningURL, catalog: [:]).isEnabled)
        XCTAssertTrue(TurnRecipes(url: recipesURL).all.isEmpty)
        recipes.learn(chat: chat, request: waiting)
        XCTAssertTrue(recipes.all.isEmpty)

        learning.isEnabled = true
        XCTAssertNil(learning.hint(for: request, chat: chat))
        recipes.note(body: try body(for: request))
        recipes.learn(chat: chat, request: request)
        XCTAssertNotNil(learning.hint(for: request, chat: chat))
    }

    func testResetReportsAnUnwritableShortcutStoreAndCanBeRetried() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let recipesURL = root.appendingPathComponent("recipes.json")
        try FileManager.default.createDirectory(at: recipesURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let recipes = TurnRecipes(url: recipesURL)
        let learning = ToolLearning(url: nil, recipes: recipes, catalog: [:])
        let command = server(learning, in: root)
        XCTAssertEqual(command.command("/tools learned reset"), CoreL10n.tr("command.general.couldnt.erase.tool.learning"))

        try FileManager.default.removeItem(at: recipesURL)
        XCTAssertEqual(command.command("/tools learned reset"), CoreL10n.tr("command.general.erased.what.the.agent.learned.about.its"))
        XCTAssertTrue(TurnRecipes(url: recipesURL).all.isEmpty)
    }
}
