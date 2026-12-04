import XCTest
@testable import HarnessCore

final class FakeDesignTelegram {
    private let lock = NSLock()
    var screens: [String: String]
    var current: [String: Any]? = ["id": "settings.archive", "title": "Archive", "locked": false]
    var components = ""
    var prelude = "| Constant | Value | Use |\n|---|---|---|\n| `pageInset` | 20 | Side inset of the page |\n| `rowInset` | 14 | Padding inside a row |\n\n| Component | Behaviour |\n|---|---|\n| `Card { }` | a run of rows |\n| `Row(id:height:enabled:) { }` | a row |"
    var editFailures: [String] = []
    var missing: Set<String> = []
    var version = 1
    private(set) var calls: [(name: String, params: [String: Any])] = []

    init(screens: [String: String]) {
        self.screens = screens
    }

    var names: [String] {
        lock.lock()
        defer { lock.unlock() }
        return calls.map(\.name)
    }

    func params(_ name: String) -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return calls.filter { $0.name == name }.map(\.params)
    }

    static func json(_ object: [String: Any]) -> ActionOutcome {
        return .success((try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    struct Refusal: Error {
        let message: String
    }

    static func telegramApply(_ edits: [[String: Any]], to base: String) -> Result<String, Refusal> {
        var text = base
        for (index, edit) in edits.enumerated() {
            guard let old = edit["old"] as? String, !old.isEmpty, let first = text.range(of: old) else {
                return .failure(Refusal(message: "edit \(index + 1): old text is not in the screen; copy it exactly from loom_read_screen, including spaces"))
            }
            if text.range(of: old, range: text.index(after: first.lowerBound) ..< text.endIndex) != nil {
                return .failure(Refusal(message: "edit \(index + 1): old text occurs more than once; include more of the surrounding lines"))
            }
            text.replaceSubrange(first, with: edit["new"] as? String ?? "")
        }
        return .success(text)
    }

    func action(_ name: String, _ params: [String: Any]) -> ActionOutcome {
        lock.lock()
        calls.append((name, params))
        lock.unlock()
        if missing.contains(name) {
            return .failure(ActionBroker.missingInApp(name))
        }
        switch name {
        case "loom_current_screen":
            return current.map(FakeDesignTelegram.json) ?? .failure("no Loom screen is in front")
        case "loom_read_screen":
            guard let id = params["id"] as? String, let source = screens[id] else {
                return .failure("unknown screen; see loom_list_screens")
            }
            return FakeDesignTelegram.json(["id": id, "source": source, "contract": []])
        case "loom_version":
            return FakeDesignTelegram.json(["flavour": "beta", "build": "283673", "revision": 0, "abi": 7])
        case "loom_docs":
            return FakeDesignTelegram.json(["text": prelude])
        case "loom_read_components":
            return FakeDesignTelegram.json(["source": components])
        case "loom_edit_screen":
            if !editFailures.isEmpty {
                return .failure(editFailures.removeFirst())
            }
            let id = params["id"] as? String ?? ""
            guard let base = screens[id] else {
                return .failure("unknown screen")
            }
            switch FakeDesignTelegram.telegramApply(params["edits"] as? [[String: Any]] ?? [], to: base) {
            case let .success(text):
                screens[id] = text
                version += 1
                return FakeDesignTelegram.json(["installed": true, "id": id, "diff": "@@ -1 +1 @@", "version": version, "versions": version + 1, "canUndo": true, "canRedo": false])
            case let .failure(refusal):
                return .failure(refusal.message)
            }
        case "loom_write_components":
            components = params["source"] as? String ?? ""
            version += 1
            return FakeDesignTelegram.json(["written": [], "version": version, "versions": version + 1, "canUndo": true, "canRedo": false])
        case "loom_undo", "loom_redo", "loom_goto":
            version = name == "loom_goto" ? params["version"] as? Int ?? 0 : version + (name == "loom_undo" ? -1 : 1)
            return FakeDesignTelegram.json(["diff": "", "version": version, "versions": 4, "canUndo": version > 0, "canRedo": version < 3])
        case "loom_history":
            return FakeDesignTelegram.json(["current": version, "versions": [["version": 0, "request": "", "date": 0, "summary": "original"]]])
        default:
            return .failure(ActionBrokerError.unknownAction(name).description)
        }
    }
}

final class FakeDesignModel {
    private let lock = NSLock()
    private var answers: [Result<String, HarnessFailure>]
    var delay: TimeInterval = 0
    private(set) var prompts: [(system: String, user: String, route: String)] = []

    init(_ answers: [String]) {
        self.answers = answers.map { .success($0) }
    }

    init(results: [Result<String, HarnessFailure>]) {
        answers = results
    }

    var calls: [(system: String, user: String, route: String)] {
        lock.lock()
        defer { lock.unlock() }
        return prompts
    }

    func complete(_ system: String, _ user: String, _ route: String) -> Result<String, HarnessFailure> {
        lock.lock()
        prompts.append((system, user, route))
        let next = answers.isEmpty ? .failure(HarnessFailure("no scripted answer")) : answers.removeFirst()
        lock.unlock()
        if delay > 0 {
            Thread.sleep(forTimeInterval: delay)
        }
        return next
    }
}

final class DesignLaneTests: XCTestCase {
    static let screen = """
    meta analytics = "settings.archive"

    state items = []
    state title = "Archive"

    on open(id) {
        navigate.push(id)
        log("opened")
        log("again")
    }

    component ArchiveRow(item) {
        Row(id: item.id) {
            RowTitle(text: item.title)
            RowNext()
        }
    }

    SettingsScreen {
        Header(text: title)
        Card {
            for item in items {
                ArchiveRow(item: item)
            }
        }
        Text("Footer").padding(h: 20).font(size: 13)
    }
    """

    var lines: [String] = []
    let lock = NSLock()

    func record(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var journal: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    func lane(_ telegram: FakeDesignTelegram, _ model: FakeDesignModel, sheets: DesignCheatSheets = DesignCheatSheets(url: nil)) -> DesignLane {
        let lane = DesignLane(action: telegram.action, complete: model.complete, sheets: sheets, log: record)
        lane.chat = { "-268268" }
        return lane
    }

    static func answer(_ edits: [[String: Any]], summary: String = "bigger footer") -> String {
        let data = try? JSONSerialization.data(withJSONObject: ["edits": edits, "summary": summary])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    func steps() -> [String] {
        return journal.map { line in
            String(line.split(separator: " ").first ?? "") + (line.hasPrefix("model call") ? " call" : "")
        }
    }

    func testTheCurrentScreenChangesInOneModelCallAndTheStepsAreJournalled() throws {
        let telegram = FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen])
        let model = FakeDesignModel([DesignLaneTests.answer([["old": "\tText(\"Footer\").padding(h: 20).font(size: 13)", "new": "\tText(\"Footer\").padding(h: pageInset).font(size: 15)", "line": 26]])])
        let lane = lane(telegram, model)
        var applied: [DesignChange] = []
        lane.applied = { applied.append($0) }
        let reply = lane.change(request: "сделай подпись внизу крупнее", id: nil)
        XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(reply.body)")
        XCTAssertEqual(telegram.names, ["loom_current_screen", "loom_read_screen", "loom_version", "loom_docs", "loom_read_components", "loom_edit_screen"])
        let edit = try XCTUnwrap(telegram.params("loom_edit_screen").first)
        XCTAssertEqual(edit["id"] as? String, "settings.archive")
        XCTAssertEqual(edit["request"] as? String, "сделай подпись внизу крупнее")
        XCTAssertEqual(edit["summary"] as? String, "bigger footer")
        XCTAssertEqual(edit["edits"] as? [[String: String]], [["old": "    Text(\"Footer\").padding(h: 20).font(size: 13)", "new": "    Text(\"Footer\").padding(h: pageInset).font(size: 15)"]], "tabs in the prompt go back to the screen's own indentation")
        XCTAssertTrue(telegram.screens["settings.archive"]?.contains("font(size: 15)") == true)
        let result = try XCTUnwrap(reply.body["result"] as? [String: Any])
        XCTAssertEqual(result["screen"] as? String, "settings.archive")
        XCTAssertEqual(result["title"] as? String, "Archive")
        XCTAssertEqual(result["version"] as? Int, 2)
        XCTAssertEqual(result["canUndo"] as? Bool, true)
        XCTAssertTrue((result["next"] as? String ?? "").contains("one short line"))
        XCTAssertEqual(applied.map(\.screen), ["settings.archive"])
        XCTAssertEqual(applied.first?.chat, "-268268")
        let prompt = try XCTUnwrap(model.calls.first)
        XCTAssertEqual(prompt.route, LLMPolicy.designRoute)
        XCTAssertTrue(prompt.system.contains("pageInset = 20"), "the cheat sheet carries the layout constants")
        XCTAssertTrue(prompt.system.contains("Row(id:height:enabled:) { }"))
        XCTAssertTrue(prompt.user.contains("26|\tText(\"Footer\").padding(h: 20).font(size: 13)"), prompt.user)
        XCTAssertTrue(prompt.user.contains("Request: сделай подпись внизу крупнее"))
        XCTAssertEqual(steps(), ["start", "resolve", "read", "cheat", "prompt", "model call", "apply", "total"])
        print(journal.map { "[design] " + $0 }.joined(separator: "\n"))
    }

    func testAGivenIdSkipsResolutionAndTheCheatSheetIsCachedPerTelegramVersion() throws {
        let telegram = FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen])
        let edit: [String: Any] = ["old": "Header(text: title)", "new": "Header(text: title, tight: true)"]
        let model = FakeDesignModel([DesignLaneTests.answer([edit]), DesignLaneTests.answer([["old": "RowNext()", "new": "RowNext(gap: 3)"]])])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("design-sheet-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let sheets = DesignCheatSheets(url: url)
        let lane = lane(telegram, model, sheets: sheets)
        XCTAssertEqual(lane.change(request: "tighter header", id: "settings.archive").body["ok"] as? Bool, true)
        XCTAssertEqual(lane.change(request: "closer arrow", id: "settings.archive").body["ok"] as? Bool, true)
        XCTAssertEqual(telegram.names.filter { $0 == "loom_current_screen" }.count, 0)
        XCTAssertEqual(telegram.names.filter { $0 == "loom_docs" }.count, 1, "the cheat sheet is built once per Telegram version")
        XCTAssertEqual(telegram.names.filter { $0 == "loom_version" }.count, 1, "the version is remembered for a while too")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let fresh = DesignCheatSheets(url: url)
        XCTAssertTrue(fresh.sheet(action: telegram.action).cached, "a restart reuses the cached sheet for the same version")
        XCTAssertTrue(journal.contains { $0.hasPrefix("resolve id=settings.archive (given)") })
        XCTAssertTrue(journal.contains { $0.contains("(cached,") })
    }

    func testOneRetryOnACompileErrorIncludesTheErrorAndItsLines() throws {
        let telegram = FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen])
        telegram.editFailures = ["the source does not compile (26:44 unknown modifier glow); fix it with loom_check before asking the user"]
        let model = FakeDesignModel([
            DesignLaneTests.answer([["old": "\tText(\"Footer\").padding(h: 20).font(size: 13)", "new": "\tText(\"Footer\").padding(h: 20).font(size: 13).glow(4)", "line": 26]]),
            DesignLaneTests.answer([["old": "\tText(\"Footer\").padding(h: 20).font(size: 13)", "new": "\tText(\"Footer\").padding(h: 20).font(size: 13).shadow()", "line": 26]]),
        ])
        let reply = lane(telegram, model).change(request: "make the footer glow", id: "settings.archive")
        XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(reply.body)")
        XCTAssertEqual(model.calls.count, 2)
        let retry = try XCTUnwrap(model.calls.last?.user)
        XCTAssertTrue(retry.contains("doesn't compile: 26:44 unknown modifier glow"), retry)
        XCTAssertTrue(retry.contains(".glow(4)"), "the failed edits and the line they broke are in the retry")
        XCTAssertTrue(retry.contains("25|"), "the lines around the error are numbered")
        XCTAssertLessThan(model.calls[1].system.utf8.count + retry.utf8.count, DesignPrompt.limit)
        XCTAssertEqual(telegram.names.filter { $0 == "loom_edit_screen" }.count, 2)
        XCTAssertTrue(telegram.screens["settings.archive"]?.contains(".shadow()") == true)
        XCTAssertTrue(journal.contains { $0.hasPrefix("retry: it doesn't compile") })

        let stubborn = FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen])
        stubborn.editFailures = ["the source does not compile (26:44 unknown modifier glow); fix it", "the source does not compile (26:44 unknown modifier glow); fix it"]
        let again = FakeDesignModel([DesignLaneTests.answer([["old": "RowNext()", "new": "RowNext().glow()"]]), DesignLaneTests.answer([["old": "RowNext()", "new": "RowNext().glow(2)"]])])
        let failed = lane(stubborn, again).change(request: "glow", id: "settings.archive")
        XCTAssertEqual(failed.body["ok"] as? Bool, false)
        XCTAssertEqual(again.calls.count, 2, "only one retry")
        XCTAssertTrue((failed.body["error"] as? String ?? "").contains("nothing changed"))
    }

    func testALockedScreenIsRefusedBeforeAnyModelCall() {
        let telegram = FakeDesignTelegram(screens: [:])
        telegram.current = ["id": "settings.passcode", "title": "Passcode", "locked": true]
        let model = FakeDesignModel([])
        let reply = lane(telegram, model).change(request: "bigger digits", id: nil)
        XCTAssertEqual(reply.body["ok"] as? Bool, false)
        XCTAssertTrue((reply.body["error"] as? String ?? "").contains("settings.passcode is a locked screen"))
        XCTAssertTrue(model.calls.isEmpty)
        XCTAssertEqual(telegram.names, ["loom_current_screen"])

        let given = FakeDesignTelegram(screens: ["settings.passcode": DesignLaneTests.screen])
        given.editFailures = ["settings.passcode is a locked screen: sign-in, passcode, proxy, recovery, payments and privacy screens can't be changed"]
        let answered = lane(given, FakeDesignModel([DesignLaneTests.answer([["old": "RowNext()", "new": "RowNext(gap: 3)"]])])).change(request: "closer arrow", id: "settings.passcode")
        XCTAssertEqual(answered.body["ok"] as? Bool, false)
        XCTAssertTrue((answered.body["error"] as? String ?? "").contains("can't be changed"))
        XCTAssertEqual(given.names.filter { $0 == "loom_edit_screen" }.count, 1, "a refusal is not retried")
    }

    func testTheModelTimeoutStopsWithoutChangingAnything() {
        let telegram = FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen])
        let model = FakeDesignModel([DesignLaneTests.answer([["old": "RowNext()", "new": "RowNext(gap: 3)"]])])
        model.delay = 1
        let lane = lane(telegram, model)
        lane.modelTimeout = 0.2
        let started = Date()
        let reply = lane.change(request: "closer arrow", id: "settings.archive")
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.9)
        XCTAssertEqual(reply.body["ok"] as? Bool, false)
        XCTAssertTrue((reply.body["error"] as? String ?? "").contains("didn't answer"))
        XCTAssertFalse(telegram.names.contains("loom_edit_screen"))
        XCTAssertTrue(journal.contains { $0.contains("no answer in") })

        let slow = FakeDesignModel(results: [.failure(HarnessFailure("the model didn't answer", retryable: true))])
        let quiet = self.lane(FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen]), slow).change(request: "closer arrow", id: "settings.archive")
        XCTAssertTrue((quiet.body["error"] as? String ?? "").contains("didn't answer"))
    }

    func testARefusedDesignModelFallsBackToTheFastLaneOnce() {
        let telegram = FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen])
        let model = FakeDesignModel(results: [.failure(HarnessFailure("model claude-haiku-9 not found")), .success(DesignLaneTests.answer([["old": "RowNext()", "new": "RowNext(gap: 3)"]]))])
        let lane = lane(telegram, model)
        var refused = 0
        lane.refuseModel = {
            refused += 1
            return "claude-haiku-9"
        }
        XCTAssertEqual(lane.change(request: "closer arrow", id: "settings.archive").body["ok"] as? Bool, true)
        XCTAssertEqual(model.calls.map(\.route), [LLMPolicy.designRoute, LLMPolicy.designRoute], "the second call goes out without the refused model, never on the background lane deep memory's budget counts")
        XCTAssertEqual(refused, 1)
    }

    func testAnOlderTelegramDegradesWithAClearMessage() {
        let telegram = FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen])
        telegram.missing = ["loom_current_screen"]
        let reply = lane(telegram, FakeDesignModel([])).change(request: "bigger", id: nil)
        XCTAssertEqual(reply.body["ok"] as? Bool, false)
        XCTAssertTrue((reply.body["error"] as? String ?? "").contains("update Telegram"), "\(reply.body)")
    }

    func testTheModelCanAskForHiddenLinesOnce() throws {
        let screen = DesignLaneTests.largeScreen(lines: 1_000)
        let telegram = FakeDesignTelegram(screens: ["big.screen": screen])
        let source = DesignSource(screen)
        let hidden = try XCTUnwrap(source.render(budget: 14_000).hidden.first)
        let target = source.lines[hidden.lowerBound]
        let first = try JSONSerialization.data(withJSONObject: ["need": [[hidden.lowerBound, hidden.lowerBound + 2]]])
        let model = FakeDesignModel([String(decoding: first, as: UTF8.self), DesignLaneTests.answer([["old": target.trimmingCharacters(in: .whitespaces), "new": target.trimmingCharacters(in: .whitespaces) + " ", "line": hidden.lowerBound + 1]])])
        let reply = lane(telegram, model).change(request: "change line", id: "big.screen")
        XCTAssertEqual(model.calls.count, 2)
        XCTAssertTrue(model.calls[1].user.contains("\(hidden.lowerBound + 1)|"), "the asked lines are shown the second time")
        XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(reply.body)")
        XCTAssertTrue(journal.contains { $0.hasPrefix("the model asked for lines") })
    }

    func testAppWideSpacingGoesToTheComponentConstants() throws {
        let telegram = FakeDesignTelegram(screens: [:])
        let model = FakeDesignModel([DesignLaneTests.answer([["old": "", "new": "let pageInset = 16\nlet rowInset = 12"]], summary: "tighter insets")])
        let sheets = DesignCheatSheets(url: nil)
        let reply = lane(telegram, model, sheets: sheets).change(request: "make everything more compact", id: "components")
        XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(reply.body)")
        XCTAssertEqual(telegram.components, "let pageInset = 16\nlet rowInset = 12")
        let write = try XCTUnwrap(telegram.params("loom_write_components").first)
        XCTAssertEqual(write["request"] as? String, "make everything more compact")
        XCTAssertTrue(model.calls.first?.system.contains("overriding layout constants") == true)
        XCTAssertFalse(telegram.names.contains("loom_edit_screen"))
        _ = sheets.sheet(action: telegram.action)
        XCTAssertEqual(telegram.names.filter { $0 == "loom_docs" }.count, 2, "writing the components drops the cached cheat sheet")
    }

    func testPromptStaysUnder24KBForAThousandLineScreen() throws {
        let screen = DesignLaneTests.largeScreen(lines: 1_000)
        XCTAssertGreaterThan(screen.utf8.count, 40_000)
        let preludeDoc = DesignLaneTests.repository.appendingPathComponent("packages/LoomTelegram/Sources/LoomTelegram/Resources/prelude.md")
        let prelude = (try? String(contentsOf: preludeDoc, encoding: .utf8)) ?? FakeDesignTelegram(screens: [:]).prelude
        let sheet = DesignCheatSheet.make(prelude: prelude, components: "let pageInset = 16\ncomponent Badge(text) { Text(text) }")
        XCTAssertLessThanOrEqual(sheet.utf8.count, DesignCheatSheet.limit)
        let prompt = DesignPrompt.make(screen: "big.screen", title: "", request: String(repeating: "make it nicer ", count: 200), sheet: sheet, source: DesignSource(screen))
        XCTAssertLessThan(prompt.bytes, DesignPrompt.limit)
        XCTAssertFalse(prompt.hidden.isEmpty)
        XCTAssertTrue(prompt.user.contains("1|meta analytics"), "the top of the screen stays visible")
        let retry = DesignPrompt.make(screen: "big.screen", title: "", request: "nicer", sheet: sheet, source: DesignSource(screen), keep: [500 ... 520], extra: String(repeating: "x", count: 5_000))
        XCTAssertLessThan(retry.bytes, DesignPrompt.limit)
        XCTAssertTrue(retry.user.contains("510|"))
        var sizes: [Int] = []
        var slowest: TimeInterval = 0
        let packages = DesignLaneTests.repository.appendingPathComponent("packages")
        let screens = FileManager.default.enumerator(at: packages, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "loom" && $0.deletingLastPathComponent().lastPathComponent == "Loom" && !$0.path.contains("/Tests/") && !$0.path.contains("/packages/Loom/") } ?? []
        for url in screens {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let started = ProcessInfo.processInfo.systemUptime
            let real = DesignPrompt.make(screen: url.deletingPathExtension().lastPathComponent, title: "", request: "make the header bigger", sheet: sheet, source: DesignSource(text))
            slowest = max(slowest, ProcessInfo.processInfo.systemUptime - started)
            XCTAssertLessThan(real.bytes, DesignPrompt.limit, url.lastPathComponent)
            sizes.append(real.bytes)
        }
        sizes.sort()
        print("design prompts: synthetic 1,000-line screen \(prompt.bytes) bytes; \(sizes.count) real screens, median \(sizes.isEmpty ? 0 : sizes[sizes.count / 2]) bytes, largest \(sizes.last ?? 0) bytes, slowest build \(Int(slowest * 1000)) ms; cheat sheet \(sheet.utf8.count) bytes")
    }

    func testPatchesKeepIndentationAndMakeUniqueWireEdits() throws {
        let base = "VStack {\n    Text(\"A\")\n        .padding(4)\n    Text(\"B\")\n        .padding(4)\n}"
        let source = DesignSource(base)
        XCTAssertEqual(source.unit, 4)
        let twice = DesignPatch.apply([DesignEdit(old: "\t\t.padding(4)", new: "\t\t.padding(8)", line: 5)], to: base, source: source)
        let patch = try twice.get()
        XCTAssertEqual(patch.text, "VStack {\n    Text(\"A\")\n        .padding(4)\n    Text(\"B\")\n        .padding(8)\n}")
        XCTAssertEqual(patch.wire.count, 1)
        let wire = try XCTUnwrap(patch.wire.first)
        XCTAssertEqual(DesignPatch.occurrences(wire["old"] ?? "", in: base).count, 1, "the edit carries enough lines to be unique")
        XCTAssertEqual(try FakeDesignTelegram.telegramApply(patch.wire, to: base).get(), patch.text)
        if case .success = DesignPatch.apply([DesignEdit(old: "\t\t.padding(4)", new: "\t\t.padding(8)")], to: base, source: source) {
            XCTFail("an ambiguous edit without a line is refused")
        }
        let loose = try DesignPatch.apply([DesignEdit(old: "  Text(\"B\")\n      .padding(4)", new: "  Text(\"B\")\n      .padding(6)\n      .bold()")], to: base, source: source).get()
        XCTAssertEqual(loose.text, "VStack {\n    Text(\"A\")\n        .padding(4)\n    Text(\"B\")\n        .padding(6)\n        .bold()\n}", "a wrongly indented old still matches whole lines and new keeps the screen's indentation")
        XCTAssertEqual(try FakeDesignTelegram.telegramApply(loose.wire, to: base).get(), loose.text)
        if case .success = DesignPatch.apply([DesignEdit(old: "Text(\"C\")", new: "Text(\"D\")")], to: base, source: source) {
            XCTFail("an old text that isn't there is refused")
        }
    }

    func testAnswersAreStrictJSON() {
        XCTAssertEqual(try DesignAnswer.parse("```json\n{\"edits\":[{\"old\":\"a\",\"new\":\"b\",\"line\":3}],\"summary\":\"x\"}\n```", lines: 10).get().edits, [DesignEdit(old: "a", new: "b", line: 3)])
        XCTAssertEqual(try DesignAnswer.parse("{\"need\":[[5,900]]}", lines: 100).get().need, [5 ... 100])
        XCTAssertEqual(try DesignAnswer.parse("{\"error\":\"no such button here\"}", lines: 10).get().refusal, "no such button here")
        if case .success = DesignAnswer.parse("Sure! I made it bigger.", lines: 10) { XCTFail("prose is refused") }
        if case .success = DesignAnswer.parse("{\"edits\":[{\"old\":1}]}", lines: 10) { XCTFail("typed fields are checked") }
        if case .success = DesignAnswer.parse("{\"edits\":[]}", lines: 10) { XCTFail("an empty answer is refused") }
    }

    func testTheFastestModelAndLowestEffortPerProvider() {
        let anthropic: Set<String> = ["claude-sonnet-5-5", "claude-haiku-5-5-20261101", "claude-opus-5-5"]
        XCTAssertEqual(DesignModel.pick(provider: "anthropic", model: "claude-opus-5-5", fastModel: "", listed: anthropic), "claude-haiku-5-5-20261101")
        XCTAssertNil(DesignModel.pick(provider: "anthropic", model: "claude-opus-5-5", fastModel: "claude-sonnet-5-5", listed: anthropic), "the user's own fast model wins")
        XCTAssertNil(DesignModel.pick(provider: "anthropic", model: "claude-opus-5-5", fastModel: "", listed: nil), "unlisted models are never guessed")
        XCTAssertEqual(DesignModel.pick(provider: "openrouter", model: "anthropic/claude-sonnet-5.5", fastModel: "", listed: ["anthropic/claude-haiku-5.5", "openai/gpt-5-mini"]), "anthropic/claude-haiku-5.5")
        XCTAssertEqual(DesignModel.pick(provider: "openrouter", model: "openai/gpt-6", fastModel: "", listed: ["anthropic/claude-haiku-5.5", "openai/gpt-5-mini"]), "openai/gpt-5-mini", "the fast sibling stays in the user's model family")
        XCTAssertNil(DesignModel.pick(provider: "ollama", model: "qwen3", fastModel: "", listed: ["qwen3"]))
        XCTAssertEqual(DesignModel.pick(provider: "anthropic", model: "x", fastModel: "", listed: anthropic, refused: ["claude-haiku-5-5-20261101"]), nil)
        XCTAssertEqual(DesignModel.lowestEffort(ModelEffortCatalog.table(provider: "openai", model: "gpt-5-mini")), "minimal")
        XCTAssertEqual(DesignModel.lowestEffort(ModelEffortCatalog.table(provider: "openai", model: "gpt-5.1")), "none")
        XCTAssertEqual(DesignModel.lowestEffort(ModelEffortCatalog.table(provider: "anthropic", model: "claude-haiku-5-5")), "low")
        XCTAssertEqual(DesignModel.lowestEffort(nil), "low")
        let choice = DesignModelChoice()
        XCTAssertEqual(choice.model(provider: "anthropic", model: "x", fastModel: "", listed: anthropic), "claude-haiku-5-5-20261101")
        XCTAssertEqual(choice.refuseCurrent(), "claude-haiku-5-5-20261101")
        XCTAssertNil(choice.model(provider: "anthropic", model: "x", fastModel: "", listed: anthropic), "a refused model isn't picked again for a while")
    }

    func testTheProxyRoutesDesignCallsToTheFastModelWithTheLowestEffort() throws {
        let policy = LLMPolicy(defaultModel: "gpt-6", allowedModels: [], maxTokens: 8_000, effort: "high", provider: "openai", lanes: [.fast: .init(model: "gpt-6", effort: "low"), .deep: .init(model: "gpt-6", effort: "high")])
        let body = try JSONSerialization.data(withJSONObject: ["model": LLMPolicy.designRoute, "max_tokens": 2048, "reasoning_effort": "low", "messages": [["role": "user", "content": "x"]]])
        let efforts: (String) -> ModelEfforts? = { ModelEffortCatalog.table(provider: "openai", model: $0) }
        guard case let .forward(_, forwarded, _) = policy.decide(path: "/llm/v1/chat/completions", method: "POST", body: body, efforts: efforts, design: { "gpt-5-mini" }) else {
            return XCTFail("forwarded")
        }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: forwarded) as? [String: Any])
        XCTAssertEqual(object["model"] as? String, "gpt-5-mini")
        XCTAssertEqual(object["reasoning_effort"] as? String, "minimal")
        guard case let .forward(_, fallback, _) = policy.decide(path: "/llm/v1/chat/completions", method: "POST", body: body, efforts: efforts) else {
            return XCTFail("forwarded")
        }
        XCTAssertEqual((try JSONSerialization.jsonObject(with: fallback) as? [String: Any])?["model"] as? String, "gpt-6", "without a design model the fast lane's model answers")
    }

    func testUndoRedoGotoAndHistoryPassThroughToTelegram() throws {
        let names = Set(ToolCatalog.telegram.names)
        for tool in DesignLane.historyActions + ["loom_current_screen"] {
            XCTAssertTrue(names.contains(tool), tool)
            XCTAssertNotNil(ActionBroker.actions[tool], tool)
        }
        let componentsListed = TelegramCatalog.tool("loom_write_components") != nil
        XCTAssertEqual(names.contains("loom_write_components"), componentsListed, "the agent gets the component library only when Telegram lists it")
        XCTAssertEqual(ActionBroker.actions["loom_write_components"] != nil, componentsListed)
        XCTAssertNotNil(ActionBroker.timeouts["loom_write_components"], "the broker always sends it for change_design")
        let goto = try XCTUnwrap(ToolCatalog.telegram.tools.first { $0["name"] as? String == "loom_goto" })
        XCTAssertEqual((goto["inputSchema"] as? [String: Any])?["required"] as? [String], ["id", "version"])
        let broker = ActionBroker(journal: Journal(url: nil))
        let telegram = FakeDesignTelegram(screens: [:])
        let app = FakeApp(broker: broker) { request in
            telegram.action(request.action, request.json["params"] as? [String: Any] ?? [:])
        }
        defer { app.stop() }
        app.waitUntilConnected()
        let handler = TelegramToolHandler(broker: broker)
        let undo = handler.call("loom_undo", body: try JSONSerialization.data(withJSONObject: ["id": "settings.archive"]))
        XCTAssertEqual(undo.body["ok"] as? Bool, true, "\(undo.body)")
        XCTAssertEqual((undo.body["result"] as? [String: Any])?["version"] as? Int, 0)
        XCTAssertEqual(handler.call("loom_redo", body: try JSONSerialization.data(withJSONObject: ["id": "settings.archive"])).body["ok"] as? Bool, true)
        let back = handler.call("loom_goto", body: try JSONSerialization.data(withJSONObject: ["id": "settings.archive", "version": 0]))
        XCTAssertEqual((back.body["result"] as? [String: Any])?["canRedo"] as? Bool, true)
        XCTAssertEqual(handler.call("loom_history", body: try JSONSerialization.data(withJSONObject: ["id": "settings.archive"])).body["ok"] as? Bool, true)
        XCTAssertEqual(telegram.names, ["loom_undo", "loom_redo", "loom_goto", "loom_history"])
        XCTAssertEqual(telegram.params("loom_goto").first?["version"] as? Int, 0)
        let components = handler.call("loom_write_components", body: try JSONSerialization.data(withJSONObject: ["source": "let pageInset = 1"]))
        XCTAssertEqual(components.body["ok"] as? Bool, componentsListed, "\(components.body)")
        XCTAssertEqual(telegram.names.contains("loom_write_components"), componentsListed)
        broker.reportAppTools(Set(TelegramCatalog.tools.map(\.name)).subtracting(["loom_undo"]))
        let older = handler.call("loom_undo", body: try JSONSerialization.data(withJSONObject: ["id": "settings.archive"]))
        XCTAssertTrue((older.body["error"] as? String ?? "").contains("needs a newer Telegram"))
    }

    func testTheEndToEndPathThroughTheActionBrokerIsMeasured() throws {
        let broker = ActionBroker(journal: Journal(url: nil))
        let telegram = FakeDesignTelegram(screens: ["settings.archive": DesignLaneTests.screen])
        let app = FakeApp(broker: broker) { request in
            telegram.action(request.action, request.json["params"] as? [String: Any] ?? [:])
        }
        defer { app.stop() }
        app.waitUntilConnected()
        let model = FakeDesignModel([DesignLaneTests.answer([["old": "RowNext()", "new": "RowNext(gap: 3)", "line": 15]])])
        model.delay = 0.05
        let lane = DesignLane(action: { name, params in
            broker.call(action: name, paramsJSON: (try? JSONSerialization.data(withJSONObject: params)) ?? Data(), fromAgent: true)
        }, complete: model.complete, sheets: DesignCheatSheets(url: nil), log: record)
        let reply = lane.change(request: "move the arrow closer", id: nil, marks: [InjectionGuard.taintedParameter: true, InjectionGuard.saidParameter: "x"])
        XCTAssertEqual(reply.body["ok"] as? Bool, true, "\(reply.body)")
        XCTAssertEqual(telegram.params("loom_edit_screen").first?[InjectionGuard.taintedParameter] as? Bool, true, "the conversation's taint reaches Telegram with the edit")
        XCTAssertEqual(steps(), ["start", "resolve", "read", "cheat", "prompt", "model call", "apply", "total"])
        let total = try XCTUnwrap(journal.last.flatMap { Double($0.components(separatedBy: " ")[1]) })
        XCTAssertLessThan(total, 2)
        print(journal.map { "[design] " + $0 }.joined(separator: "\n"))
    }

    func testTheGuardAndLockdownCoverScreenChanges() {
        XCTAssertTrue(InjectionGuard.persistingTools["harness"]?.contains(DesignTools.changeDesign) == true)
        XCTAssertFalse(InjectionGuard.othersMayUse(service: "harness", tool: DesignTools.changeDesign))
        XCTAssertFalse(InjectionGuard.othersMayUse(service: "telegram", tool: "loom_undo"))
        XCTAssertTrue(InjectionGuard.othersMayUse(service: "telegram", tool: "loom_history"))
        XCTAssertFalse(LockdownPolicy.allows(service: "harness", tool: DesignTools.changeDesign))
        for tool in ["loom_undo", "loom_redo", "loom_goto", "loom_edit_screen", "loom_write_components", "loom_revert_components"] {
            XCTAssertFalse(LockdownPolicy.allows(service: "telegram", tool: tool, telegramRule: { _ in "allow" }), tool)
        }
        XCTAssertTrue(LockdownPolicy.allows(service: "telegram", tool: "loom_history"))
        let described = InjectionGuard.describe(service: "harness", tool: DesignTools.changeDesign, arguments: ToolArguments(["request": "bigger avatars"]))
        XCTAssertTrue(described.text.contains("bigger avatars"))
        let change = ToolCatalog.harness.tools.first { $0["name"] as? String == DesignTools.changeDesign }
        XCTAssertEqual((change?["inputSchema"] as? [String: Any])?["required"] as? [String], ["request"])
    }

    static var repository: URL {
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    static func largeScreen(lines count: Int) -> String {
        var lines = ["meta analytics = \"big.screen\"", "import ui", "", "state s = ["]
        for index in 0 ..< 60 {
            lines.append("    \"slot\(index)\": \(index),")
        }
        lines.append("] from ui.state()")
        lines.append("")
        var handler = 0
        while lines.count < count / 3 {
            lines.append("on action\(handler)(id) {")
            for step in 0 ..< 6 {
                lines.append("    if id == \"item\(handler)-\(step)\" { ui.toast(\"Done \(handler) \(step)\") }")
            }
            lines.append("}")
            lines.append("")
            handler += 1
        }
        var component = 0
        while lines.count < count * 2 / 3 {
            lines.append("component Part\(component)(title, value = \"\", enabled = true) {")
            lines.append("    HStack(spacing: 8) {")
            lines.append("        VStack(spacing: 2, alignment: .leading) {")
            for step in 0 ..< 4 {
                lines.append("            Text(title + \"\(step)\").font(size: 13, weight: .medium).color(enabled ? .text : .secondary).padding(bottom: 1)")
            }
            lines.append("        }.grow()")
            lines.append("        Text(value).font(.row).color(.secondary).padding(trailing: rowInset)")
            lines.append("    }.padding(h: pageInset).frame(height: listRowHeight)")
            lines.append("}")
            lines.append("")
            component += 1
        }
        lines.append("SettingsScreen {")
        var section = 0
        while lines.count < count - 1 {
            lines.append("    Header(text: \"Section \(section)\")")
            lines.append("    Card {")
            for row in 0 ..< 5 {
                lines.append("        Part\(row % max(1, component))(title: \"Row \(section).\(row)\", value: s.slot\(row)).onTap { emit(\"action\(row)\", \"item\(section)-\(row)\") }")
            }
            lines.append("    }")
            section += 1
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }
}
