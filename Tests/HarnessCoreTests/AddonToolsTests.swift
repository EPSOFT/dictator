import XCTest
@testable import HarnessCore

final class AddonToolsTests: XCTestCase {
    static let readTools = ["addon_capabilities", "addon_list", "addon_read", "addon_history", "addon_inspect"]
    static let draftTools = ["addon_new", "addon_write", "addon_check", "addon_test", "addon_preview"]
    static let changeTools = ["addon_apply", "addon_rollback", "addon_set_enabled", "addon_remove", "addon_request_permission"]

    func testTheAgentGetsEveryAddonToolWithItsRule() {
        let names = Set(ToolCatalog.telegram.names)
        XCTAssertTrue(["loom_check", "loom_render", "loom_write_screen", "loom_edit_screen", "loom_revert_screen"].allSatisfy { names.contains($0) })
        XCTAssertEqual(TelegramCatalog.tool("loom_edit_screen")?.rule, "allow")
        XCTAssertFalse(names.contains("loom_demo"))
        XCTAssertTrue(["loom_read_components", "loom_write_components", "loom_revert_components"].allSatisfy { names.contains($0) })
        XCTAssertEqual(TelegramCatalog.tool("loom_write_components")?.rule, "allow")
        XCTAssertEqual(TelegramCatalog.tool("loom_revert_components")?.rule, "allow")
        XCTAssertEqual(TelegramCatalog.tool("loom_write_screen")?.rule, "allow")
        XCTAssertEqual(TelegramCatalog.tool("loom_revert_screen")?.rule, "allow")
        for tool in ["loom_current_screen", "loom_history", "loom_undo", "loom_redo", "loom_goto"] { XCTAssertEqual(TelegramCatalog.tool(tool)?.rule, "allow", tool) }
        for tool in Self.readTools + Self.draftTools + Self.changeTools {
            XCTAssertTrue(names.contains(tool), tool)
            XCTAssertNotNil(ActionBroker.actions[tool], tool)
        }
        for tool in Self.readTools + Self.draftTools { XCTAssertEqual(TelegramCatalog.tool(tool)?.rule, "allow", tool) }
        for tool in Self.changeTools {
            XCTAssertEqual(TelegramCatalog.tool(tool)?.rule, "confirm", tool)
            XCTAssertGreaterThanOrEqual(ActionBroker.actions[tool] ?? 0, 175, tool)
        }
        XCTAssertTrue(TelegramCatalog.groups.contains { $0.id == "addons" })
        let apply = ToolCatalog.telegram.tools.first { $0["name"] as? String == "addon_apply" }
        let schema = apply?["inputSchema"] as? [String: Any]
        XCTAssertEqual(schema?["required"] as? [String], ["id", "summary"])
        XCTAssertTrue((apply?["description"] as? String ?? "").contains("install sheet"))
    }

    func testTheGuideReachesTheVMAndTheSoulTeachesTheLoop() {
        let config = HarnessConfig.default
        let guide = GuestFiles.file(named: GuestAddons.fileName, config: config) ?? ""
        for word in ["addon_capabilities", "floatingPanel", "telegram.chats.list", "messages.read", "Never use the words Loom", "confirmed_action", "telegram.messages.translate", "telegram.write.sendText"] {
            XCTAssertTrue(guide.contains(word), word)
        }
        XCTAssertFalse(guide.contains("for example a Stars balance: no telegram function reads it"))
        XCTAssertTrue(GuestScripts.bootstrap(config: config, agentAPIKey: "agent-key-0123456789").contains("fetch \(GuestAddons.fileName)"))
        let soul = GuestFiles.soul(config: config)
        XCTAssertTrue(soul.contains("mcp__telegram__addon_capabilities"))
        XCTAssertTrue(soul.contains("~/.harness/\(GuestAddons.fileName)"))
        XCTAssertTrue(soul.contains("never about Loom"))
        XCTAssertTrue(soul.contains("plugins (in any language)"))
        XCTAssertTrue(soul.contains("telegram.write.*"))
        XCTAssertTrue(soul.contains("Changing Telegram itself"))
        XCTAssertTrue(soul.contains("app-owned sheet requires direct user approval for every write"))
        XCTAssertTrue(soul.contains("Never click, simulate, or approve an app sheet for the user."))
    }

    func testScreenChangesGoStraightToTheFastLane() throws {
        let config = HarnessConfig.default
        let guide = GuestFiles.screenChangeGuide
        for word in ["first and only call is mcp__harness__change_design(request: the user's words)", "Don't read docs, screens or skills first", "don't ask first", "Undo card", "id \"components\"", "one short line", "mcp__telegram__loom_undo(id)", "loom_redo(id)", "loom_goto(id, version: 0 for the original)", "loom_history(id)", "верни как было", "назад на шаг", "the previous version", "loom_revert_components", "telegram-screen skill", "loom_pending_changes"] {
            XCTAssertTrue(guide.contains(word), word)
        }
        for word in ["dry_run", "loom_read_screen(id) once", "confirms once", "loom_docs(topic"] {
            XCTAssertFalse(guide.contains(word), word)
        }
        XCTAssertLessThan(guide.count, 1800, "the screen loop stays one short section")
        XCTAssertTrue(GuestFiles.soul(config: config).contains(guide))
        XCTAssertTrue(GuestFiles.handbook(config: config).contains("- " + guide))
        XCTAssertFalse(GuestFiles.soul(config: config).contains("follow the built-in screen loop"))
        XCTAssertTrue(GuestFiles.soul(config: config).contains("is not an add-on: call mcp__harness__change_design instead"))
        let skill = try XCTUnwrap(GuestFiles.file(named: "skills/telegram-screen.md", config: config))
        XCTAssertTrue(skill.contains("Not for changing how a screen looks; that is one call to mcp__harness__change_design"))
        XCTAssertTrue(skill.contains("call mcp__harness__change_design(request: the user's words) once"))
        XCTAssertFalse(skill.contains("dry_run"))
        XCTAssertTrue(GuestSkills.retired["telegram-screen"]?.contains("cb7342020b18d2d1818cc86593e129f152190fdb0ad4033fa0019fc36ea98783") == true, "the shipped older copy is replaced on boot")
        XCTAssertFalse(guide.contains("snow"), "effects over a screen are an overlay add-on, not a screen edit")
        let effects = GuestFiles.screenEffectsGuide
        for word in ["addon_new", "kind overlay", "screen:audio.profileplayer", "Particles(", "pass through", "never with emoji", "never tell the user to reopen"] {
            XCTAssertTrue(effects.contains(word), word)
        }
        XCTAssertTrue(GuestFiles.soul(config: config).contains(effects))
        XCTAssertTrue(GuestFiles.handbook(config: config).contains("- " + effects))
        let change = try XCTUnwrap(ToolCatalog.harness.tools.first { $0["name"] as? String == DesignTools.changeDesign })
        XCTAssertEqual((change["inputSchema"] as? [String: Any])?["required"] as? [String], ["request"])
        let edit = ToolCatalog.telegram.tools.first { $0["name"] as? String == "loom_edit_screen" }
        let schema = try XCTUnwrap(edit?["inputSchema"] as? [String: Any])
        XCTAssertEqual(schema["required"] as? [String], ["id", "edits"])
        let check = ToolCatalog.telegram.tools.first { $0["name"] as? String == "loom_check" }
        XCTAssertNotNil(((check?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["edits"])
    }

    func testLockdownKeepsOnlyReadingAddons() {
        for tool in Self.readTools { XCTAssertTrue(LockdownPolicy.allows(service: "telegram", tool: tool), tool) }
        for tool in Self.draftTools + Self.changeTools { XCTAssertFalse(LockdownPolicy.allows(service: "telegram", tool: tool), tool) }
    }

    func testChangesAreGuardedAfterReadingOthersText() {
        for tool in Self.changeTools where tool != "addon_apply" {
            XCTAssertTrue(InjectionGuard.persistingTools["telegram"]?.contains(tool) == true, tool)
        }
        for tool in Self.draftTools + ["addon_apply"] {
            XCTAssertFalse(InjectionGuard.persistingTools["telegram"]?.contains(tool) == true, tool)
        }
        XCTAssertTrue(InjectionGuard.othersMayUse(service: "telegram", tool: "addon_capabilities"))
        for tool in (Self.readTools + Self.draftTools + Self.changeTools).filter({ $0 != "addon_capabilities" }) {
            XCTAssertFalse(InjectionGuard.othersMayUse(service: "telegram", tool: tool), tool)
        }
    }

    func testDraftsAndInstallAfterOutsideContentLeaveTheConfirmationToTheInstallSheet() throws {
        let guardian = InjectionGuard()
        let session = "owner"
        var asked: [String] = []
        guardian.ask = { approval in
            asked.append(approval.kind)
            return false
        }
        guardian.turnBegan(session)
        let apply = try JSONSerialization.data(withJSONObject: ["id": "assistant.draft"])
        XCTAssertNil(guardian.check(session: session, chat: nil, service: "telegram", tool: "addon_apply", body: apply))
        XCTAssertTrue(asked.isEmpty)
        guardian.noteOutside(session, privateData: true, because: "telegram/read_messages")
        let drafts: [(String, [String: Any])] = [
            ("addon_new", ["kind": "confirmed_action", "name": "Draft reply", "id": "assistant.draft"]),
            ("addon_write", ["id": "assistant.draft", "files": ["documents/main.loom": "Text(\"Draft reply\")"]])
        ]
        for (tool, input) in drafts {
            let body = try JSONSerialization.data(withJSONObject: input)
            XCTAssertNil(guardian.check(session: session, chat: nil, service: "telegram", tool: tool, body: body), tool)
        }
        XCTAssertEqual(asked, [])
        XCTAssertNil(guardian.check(session: session, chat: nil, service: "telegram", tool: "addon_apply", body: apply))
        let result = guardian.check(session: session, chat: nil, service: "telegram", tool: "addon_remove", body: apply)
        XCTAssertEqual(result?.body["ok"] as? Bool, false)
        XCTAssertEqual(asked, ["telegram/addon_remove"])
    }

    func testBatchRequiresIndividualAddonCalls() throws {
        let guardrail = InjectionGuard()
        let arguments = try JSONSerialization.data(withJSONObject: ["calls": [
            ["name": "mcp__telegram__addon_write", "params": ["id": "assistant.notes"]]
        ]])
        let reply = guardrail.check(session: nil, chat: nil, service: "telegram", tool: "batch", body: arguments)
        XCTAssertEqual(reply?.body["ok"] as? Bool, false)
    }

    func testAScriptedTurnBuildsThroughTelegramActions() throws {
        let broker = ActionBroker(journal: Journal(url: nil))
        var drafts: [String: [String: Any]] = [:]
        var installed: [String: String] = [:]
        let lock = NSLock()
        let app = FakeApp(broker: broker) { request in
            let params = request.json["params"] as? [String: Any] ?? [:]
            let id = params["id"] as? String ?? ""
            lock.lock()
            defer { lock.unlock() }
            let body: [String: Any]
            switch request.action {
            case "addon_capabilities": body = ["matches": [["kind": "advice", "summary": "telegram.messages.search finds mentions"]]]
            case "addon_new": drafts[id] = ["documents/main.loom": "Text(\"x\")"]; body = ["id": id]
            case "addon_write": drafts[id]?.merge(params["files"] as? [String: Any] ?? [:]) { $1 }; body = ["written": Array((params["files"] as? [String: Any] ?? [:]).keys)]
            case "addon_check": body = ["compiles": drafts[id] != nil]
            case "addon_test": body = ["passed": true, "tests": [["name": "works", "passed": true]]]
            case "addon_preview": body = ["png": "/tmp/preview.png", "texts": ["Work mentions"]]
            case "addon_apply":
                guard params["_reads"] == nil else { return .failure("host-only parameter leaked") }
                installed[id] = "1.0.0"; body = ["installed": true, "version": "1.0.0"]
            default: return .failure("unexpected \(request.action)")
            }
            return .success(try! JSONSerialization.data(withJSONObject: body))
        }
        defer { app.stop() }
        app.waitUntilConnected()
        let router = ToolRouter()
        router.register("telegram", TelegramToolHandler(broker: broker))
        let id = "assistant.work-mentions"
        let script: [(String, [String: Any])] = [
            ("addon_capabilities", ["query": "unread mentions from work chats"]),
            ("addon_new", ["kind": "panel", "name": "Work mentions", "id": id]),
            ("addon_write", ["id": id, "files": ["documents/main.loom": "Text(\"Work mentions\")"]]),
            ("addon_check", ["id": id]),
            ("addon_test", ["id": id]),
            ("addon_preview", ["id": id]),
            ("addon_apply", ["id": id, "summary": "Mentions panel"])
        ]
        for (tool, arguments) in script {
            let reply = try XCTUnwrap(router.call(service: "telegram", tool: tool, body: JSONSerialization.data(withJSONObject: arguments)))
            XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(tool): \(reply.body)")
        }
        XCTAssertEqual(app.handled, script.map(\.0))
        lock.lock()
        XCTAssertEqual(installed[id], "1.0.0")
        lock.unlock()
    }
}
