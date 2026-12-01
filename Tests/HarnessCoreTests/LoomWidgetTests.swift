import XCTest
import LoomCompiler
import LoomCore
@testable import HarnessCore
@testable import LoomWidgetKit

final class LoomWidgetTests: WidgetCompilerTestCase {
    func testEveryExampleCompilesInWidgetXPCAndRenders() {
        let names = LoomWidget.exampleNames
        XCTAssertTrue(Set(["platformer", "arcade", "beacon"]).isSubset(of: names))
        XCTAssertGreaterThanOrEqual(names.count, 8)
        for name in names {
            guard let source = LoomWidget.example(name) else {
                XCTFail("\(name) is missing")
                continue
            }
            if let problem = LoomWidget.check(source) {
                XCTFail("\(name): \(problem)")
                continue
            }
            for dark in [false, true] {
                switch LoomWidget.render(source, width: 360, dark: dark) {
                case let .success(preview):
                    if !dark, ["platformer", "arcade", "beacon"].contains(name), let folder = ProcessInfo.processInfo.environment["WIDGET_SHOTS"] {
                        XCTAssertNoThrow(try preview.png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")))
                    }
                    XCTAssertTrue(preview.warnings.isEmpty, "\(name): \(preview.warnings)")
                    XCTAssertTrue(preview.errors.isEmpty, "\(name): \(preview.errors)")
                    XCTAssertGreaterThan(preview.png.count, 1000, name)
                    XCTAssertGreaterThan(preview.height, 40, name)
                    XCTAssertTrue(preview.notes.isEmpty, "\(name): \(preview.notes)")
                case let .failure(problem):
                    XCTFail("\(name) didn't render: \(problem)")
                }
            }
        }
    }

    func testInvalidSourceGetsALocatedError() {
        let problem = LoomWidget.check("state n = 0\nVStack {\n    Text(\"\\(n)\"\n}")
        XCTAssertNotNil(problem)
        XCTAssertGreaterThan(problem?.line ?? 0, 0)
        XCTAssertFalse(problem?.message.isEmpty ?? true)
    }

    func testUnknownViewIsRejected() {
        XCTAssertNotNil(LoomWidget.check("Blink(\"x\")"))
    }

    func testHostLibrariesAreRejected() {
        let telegram = LoomWidget.check("import telegram\nstate m = [] from telegram.chats.lastMessages(peerId: \"1\", count: 5)\nText(\"\\(count(m))\")")
        XCTAssertNotNil(telegram)
        let store = LoomWidget.check("import store\nstate c = 0 from store.watch(\"c\", 0)\nText(\"\\(c)\")")
        XCTAssertNotNil(store)
    }

    func testShadersAreRejected() {
        XCTAssertNotNil(LoomWidget.check("Rect().frame(width: 10, height: 10).shader(\"aurora\")"))
    }

    func testCompiledBytecodeIsNeverAccepted() throws {
        let document = try LoomWidget.compile(LoomWidget.example("counter") ?? "").get()
        let bytes = document.encoded()
        let smuggled = String(decoding: bytes, as: UTF8.self)
        XCTAssertNotNil(LoomWidget.check(smuggled))
    }

    func testSourceLimits() {
        XCTAssertNotNil(LoomWidget.sourceProblem("  "))
        XCTAssertNotNil(LoomWidget.sourceProblem(String(repeating: "/", count: LoomWidget.maxSourceBytes + 1)))
    }

    func testPayloadCarriesSourceAndFallbackOnly() throws {
        let source = LoomWidget.example("counter") ?? ""
        let payload = LoomWidget.payload(source: source, width: 900, height: -3, name: "coffee", state: ["count": 2])
        XCTAssertEqual(payload["loom"] as? String, source)
        XCTAssertEqual(payload["loomVersion"] as? Int, LoomWidget.payloadVersion)
        XCTAssertEqual(payload["width"] as? Int, 600)
        XCTAssertEqual(payload["height"] as? Int, 0)
        XCTAssertEqual(payload["name"] as? String, "coffee")
        XCTAssertEqual((payload["state"] as? [String: Any])?["count"] as? Int, 2)
        XCTAssertEqual(Set(payload.keys), ["loom", "loomVersion", "width", "height", "name", "state"])
        let json = try JSONSerialization.data(withJSONObject: payload)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("loomb"))
    }

    func testStateLimit() {
        XCTAssertNil(LoomWidget.stateProblem(["a": 1]))
        XCTAssertNotNil(LoomWidget.stateProblem(["a": String(repeating: "x", count: LoomWidget.maxStateBytes)]))
    }

    func testPreviewTapsAndReportsEvents() throws {
        let preview = try LoomWidget.render(LoomWidget.example("counter") ?? "", actions: [["tap": "plus"], ["tap": "plus"]]).get()
        XCTAssertEqual(preview.state["count"] as? Int, 2)
        let poll = try LoomWidget.render(LoomWidget.example("poll") ?? "", actions: [["tap": "option-1"]]).get()
        XCTAssertTrue(poll.events.contains { $0["event"] as? String == "ask" }, "\(poll.events)")
        XCTAssertTrue(poll.notes.isEmpty, "\(poll.notes)")
    }

    func testUnknownEventIsReported() throws {
        let preview = try LoomWidget.render("Button(\"Go\") { emit(\"launch\") }.id(\"go\")", actions: [["tap": "go"]]).get()
        XCTAssertTrue(preview.notes.contains { $0.contains("launch") })
    }

    func testCalculatorHandlesKeypadInput() throws {
        let source = try XCTUnwrap(LoomWidget.example("calculator"))
        for (keys, expected) in [(["1", "2", "−", "3", "×", "2", "="], "18"), (["1", ".", "5", "+", ".", "5", "="], "2"), (["2", "÷", "0", "="], "Error")] {
            let preview = try LoomWidget.render(source, actions: keys.map { ["tap": "key-\($0)"] }).get()
            XCTAssertTrue(preview.notes.isEmpty, "\(preview.notes)")
            XCTAssertEqual(preview.state["display"] as? String, expected)
        }
    }

    func testDocsAreTheCompilersCurrentDocs() throws {
        for query in ["withAnimation", "animation Size changes"] {
            let result = try XCTUnwrap(LoomWidget.docs(query))
            XCTAssertEqual(result, LoomDocs.lookup(query))
        }
        let timer = try XCTUnwrap(LoomWidget.docs("search timer"))
        XCTAssertTrue(timer.contains("state/timers") || timer.contains("timer/"), timer)
        XCTAssertLessThanOrEqual(timer.utf8.count, 6_200)
        let calculator = try XCTUnwrap(LoomWidget.docs("a calculator widget with buttons"))
        XCTAssertTrue(calculator.contains("example/calculator"), calculator)
        let language = try XCTUnwrap(LoomWidget.docs("language"))
        XCTAssertLessThanOrEqual(language.utf8.count, LoomWidget.docsLimit)
        XCTAssertTrue(language.contains("Contents:") && language.contains("widget_docs(\"language 2\")"), language)
        XCTAssertTrue(try XCTUnwrap(LoomWidget.docs("language 2")).contains("part 2 of"))
        XCTAssertTrue(LoomWidget.docs("guide")?.contains("emit(\"ask\"") == true)
        XCTAssertTrue(LoomWidget.docs("library format")?.contains("format") == true)
        XCTAssertNil(LoomWidget.docs("library telegram"))
        XCTAssertEqual(LoomWidget.docs("example calculator"), LoomWidget.example("calculator"))
        XCTAssertTrue(LoomWidget.docs("examples")?.contains("calculator") == true)
        XCTAssertFalse(LoomWidget.docs("examples")?.contains("state ") == true)
    }

    func testSendWidgetDeliversLoomSourceAndRefusesHTMLWhenOff() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        var delivered: [[String: Any]] = []
        let tasks = BackgroundTasks(journal: Journal(url: nil), link: { link }, isAppConnected: { true }, deliver: { _ in false })
        tasks.divertDelivery = { params in
            delivered.append(params)
            return true
        }
        let handler = WidgetToolHandler(tasks: tasks, library: nil, journal: Journal(url: nil))
        _ = try link.message(chat: "42", text: "make me a counter")
        let source = LoomWidget.example("counter") ?? ""
        func call(_ tool: String, _ body: [String: Any]) throws -> [String: Any] {
            handler.call(tool, body: try JSONSerialization.data(withJSONObject: body)).body
        }

        let sent = try call("send_widget", ["loom": source, "name": "coffee", "state": ["count": 3]])
        XCTAssertEqual(sent["ok"] as? Bool, true, "\(sent)")
        let widget = try XCTUnwrap(delivered.last?["widget"] as? [String: Any])
        XCTAssertEqual(widget["loom"] as? String, source)
        XCTAssertEqual(widget["loomVersion"] as? Int, 1)
        XCTAssertNil(widget["html"])
        XCTAssertEqual(widget["name"] as? String, "coffee")
        XCTAssertFalse(widget.keys.contains { $0.lowercased().contains("loomb") || $0 == "bytecode" || $0 == "document" })

        let broken = try call("send_widget", ["loom": "VStack {\n  Text(\"a\"\n}"])
        XCTAssertEqual(broken["ok"] as? Bool, false)
        XCTAssertTrue((broken["error"] as? String ?? "").contains("line"), "\(broken)")
        XCTAssertEqual(delivered.count, 1, "an invalid widget is never sent")

        let html = try call("send_widget", ["html": "<b>hi</b>"])
        XCTAssertEqual(html["ok"] as? Bool, false, "HTML widgets are gone")
        let unverified = try call("send_widget", ["loom": "Button(\"Go\") { emit(\"launch\") }"])
        XCTAssertEqual(unverified["ok"] as? Bool, true, "an unknown event only matters once it fires")
        XCTAssertEqual(delivered.count, 2)
        let runtime = try call("send_widget", ["loom": "state n = 0\nText(\"\\(n)\")", "state": ["n": String(repeating: "x", count: LoomWidget.maxStateBytes + 1)]])
        XCTAssertEqual(runtime["ok"] as? Bool, false)
        XCTAssertEqual(delivered.count, 2, "an invalid widget is never sent")
        for _ in 0..<3 {
            _ = try call("send_widget", ["loom": "Blink()"])
        }
        let gaveUp = try call("send_widget", ["loom": "Blink()"])
        XCTAssertTrue((gaveUp["error"] as? String ?? "").contains("Stop retrying"), "\(gaveUp)")
        XCTAssertEqual(delivered.count, 2)

        XCTAssertEqual(try call("check_widget", ["loom": source])["ok"] as? Bool, true)
        let preview = try XCTUnwrap(try call("preview_widget", ["loom": source, "actions": [["tap": "plus"]]])["result"] as? [String: Any])
        XCTAssertEqual(preview["mime_type"] as? String, "image/png")
        XCTAssertNotNil((preview["data"] as? String).flatMap { Data(base64Encoded: $0) })
        XCTAssertEqual((preview["state"] as? [String: Any])?["count"] as? Int, 1)
        XCTAssertTrue(((try call("widget_docs", ["query": "example poll"])["result"] as? [String: Any])?["text"] as? String ?? "").contains("emit(\"ask\""))
        let beacon = try XCTUnwrap(try call("widget_docs", ["query": "example beacon"])["result"] as? [String: Any])
        XCTAssertEqual(beacon["text"] as? String, try XCTUnwrap(LoomWidget.example("beacon")))
    }

    func testProjectsAreSentByIdAndNeverCarrySource() throws {
        let hermes = FakeHermes()
        let link = AgentLink(apiKey: "k", sessions: AgentSessions(url: nil), journal: Journal(url: nil), connect: hermes.connect)
        XCTAssertTrue(link.waitUntilReady(timeout: 5))
        var delivered: [[String: Any]] = []
        let tasks = BackgroundTasks(journal: Journal(url: nil), link: { link }, isAppConnected: { true }, deliver: { _ in false })
        tasks.divertDelivery = { params in
            delivered.append(params)
            return true
        }
        let handler = WidgetToolHandler(tasks: tasks, library: nil, journal: Journal(url: nil))
        _ = try link.message(chat: "42", text: "make me a pinball game")
        func call(_ body: [String: Any]) throws -> [String: Any] {
            handler.call("send_widget", body: try JSONSerialization.data(withJSONObject: body)).body
        }
        let first = try call(["name": "assistant.pinball", "caption": "Pinball"])
        XCTAssertEqual(first["ok"] as? Bool, true, "\(first)")
        let second = try call(["name": "assistant.pinball", "project": "assistant.pinball", "loom": "Text(\"injected\")", "width": 900])
        XCTAssertEqual(second["ok"] as? Bool, true, "\(second)")
        XCTAssertEqual(delivered.count, 2)
        for params in delivered {
            let widget = try XCTUnwrap(params["widget"] as? [String: Any])
            XCTAssertEqual(widget["project"] as? String, "assistant.pinball")
            XCTAssertNil(widget["loom"])
            XCTAssertNil(widget["name"], "a project never asks the agent for requests")
            XCTAssertLessThan(try JSONSerialization.data(withJSONObject: params).count, 200, "a send carries the id, not the source")
        }
        XCTAssertEqual((delivered.last?["widget"] as? [String: Any])?["width"] as? Int, 600)
        XCTAssertEqual(delivered.first?["text"] as? String, "Pinball")
        let wrong = try call(["name": "x", "project": "Assistant.Pinball"])
        XCTAssertEqual(wrong["ok"] as? Bool, false)
        XCTAssertEqual(delivered.count, 2)
        XCTAssertFalse(LoomWidget.isProjectID("assistant.pin.ball"))
        XCTAssertFalse(LoomWidget.isProjectID("calculator"))
        XCTAssertTrue(LoomWidget.guide.contains("assistant.<name>"))
    }

    func testGuestGetsTheLoomGuideAndPreviewsLandInTheVM() throws {
        let config = HarnessConfig.default
        let guide = GuestFiles.file(named: "WIDGETS.md", config: config) ?? ""
        XCTAssertTrue(guide.hasPrefix("# Loom widgets"))
        XCTAssertFalse(guide.contains("TelegramWidget"))
        XCTAssertNil(GuestFiles.file(named: "WIDGETS-HTML.md", config: config))
        XCTAssertNil(GuestFiles.file(named: "LOOM-LANGUAGE.md", config: config))
        for tool in ["send_widget", "check_widget", "preview_widget", "widget_docs"] {
            let schema = try XCTUnwrap(ToolCatalog.widgets.tools.first { $0["name"] as? String == tool }?["inputSchema"] as? [String: Any])
            let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
            let argument = tool == "widget_docs" ? "query" : "name"
            XCTAssertEqual(schema["required"] as? [String], [argument])
            XCTAssertNotNil(properties[argument])
            XCTAssertNil(properties["loom"])
            XCTAssertNil(properties["html"])
            XCTAssertNil(properties["engine"])
        }
    }

    func testValidWidgetPassesTheFullGateAndInvalidOnesDoNot() {
        for name in LoomWidget.exampleNames {
            XCTAssertNil(LoomWidget.verify(LoomWidget.example(name) ?? "", state: nil, width: 0, height: 0), name)
            XCTAssertNil(LoomWidget.verify(LoomWidget.example(name) ?? "", state: nil, width: 320, height: 0), name)
        }
        XCTAssertNil(LoomWidget.verify(TableCard.loom, state: TableCard(title: "3 chats", columns: ["Chat", "Unread"], rows: [["[Anna](tg://user?id=1)", "3"], ["Work", "12"], ["News", "0"]]).state, width: 0, height: 0))
        XCTAssertNil(LoomWidget.verify(ReviewCard.loom, state: ReviewCard(title: "Reply to Anna", to: "Anna", text: "See you at 7", fileName: "plan.pdf", fileSize: 12_000).state, width: 0, height: 0))
        XCTAssertNotNil(LoomWidget.verify("VStack {", state: nil, width: 0, height: 0))
        XCTAssertNotNil(LoomWidget.verify("Text(\"x\")", state: ["a": String(repeating: "x", count: LoomWidget.maxStateBytes)], width: 0, height: 0))
        XCTAssertNotNil(LoomWidget.verify("import store\nstate c = 0 from store.watch(\"c\", 0)\nText(\"\\(c)\")", state: nil, width: 0, height: 0))
    }

    func testBigTablesFitTheStateLimit() throws {
        let rows = (1...300).map { ["Chat number \($0) with a fairly long name", "\($0 * 3)", String(repeating: "note ", count: 20)] }
        let state = TableCard(title: "300 chats", columns: ["Chat", "Unread", "Note"], rows: rows).state
        XCTAssertNil(LoomWidget.stateProblem(state))
        XCTAssertGreaterThan((state["rows"] as? [[String]])?.count ?? 0, 12)
        XCTAssertNil(LoomWidget.verify(TableCard.loom, state: state, width: 0, height: 0))
    }
}
