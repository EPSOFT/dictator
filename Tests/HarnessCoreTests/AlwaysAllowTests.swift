import XCTest
@testable import HarnessCore

final class AlwaysAllowPermissionsTests: XCTestCase {
    var root: URL!
    var files: PermissionFiles!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("always-allow-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        files = PermissionFiles(telegram: root.appendingPathComponent("telegram-permissions.json"), telegramMirror: root.appendingPathComponent("mirror/telegram-permissions.json"), mac: root.appendingPathComponent("mac-permissions.json"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func write(_ json: String) throws {
        try Data(json.utf8).write(to: files.telegram, options: .atomic)
    }

    func testAnOlderFileReadsSavedMessagesAsAskAndKeepsItsRules() throws {
        try write("{\"version\":2,\"enabled\":true,\"fullAccess\":false,\"actions\":{\"send_message\":\"allow\"},\"blockedChats\":[\"@bank\"],\"maxMessages\":40}")
        let loaded = try TelegramPermissions.loadUnsealed(from: files.telegram)
        XCTAssertEqual(loaded.savedMessages, "confirm")
        XCTAssertTrue(loaded.alwaysAllow.isEmpty)
        XCTAssertEqual(loaded.actions["send_message"], "allow")
        XCTAssertEqual(loaded.blockedChats, ["@bank"])
        XCTAssertEqual(loaded.maxMessages, 40)
    }

    func testTheFileTelegramWritesIsReadAndWrittenBackUnchanged() throws {
        let fromTelegram = """
        {"actions":{"send_message":"confirm"},"alwaysAllow":[{"action":"send_message","chat":"1","title":"Mom"},{"action":"create_group"},{"action":"no_such_action"},{"action":"send_file","chat":"@bank"}],"blockedChats":[],"enabled":true,"fullAccess":false,"maxMessages":30,"savedMessages":"allow","version":2}
        """
        try write(fromTelegram)
        let loaded = try TelegramPermissions.loadUnsealed(from: files.telegram)
        XCTAssertEqual(loaded.savedMessages, "allow")
        XCTAssertEqual(loaded.alwaysAllow.map(\.json), [["action": "send_message", "chat": "1", "title": "Mom"], ["action": "create_group"]], "unknown actions and chats that aren't ids are dropped")
        try loaded.save(to: files.telegram)
        XCTAssertEqual(try TelegramPermissions.loadUnsealed(from: files.telegram), loaded)
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: files.telegram)) as? [String: Any])
        XCTAssertEqual(written["savedMessages"] as? String, "allow")
        XCTAssertEqual((written["alwaysAllow"] as? [[String: String]])?.count, 2)
        try write("{\"savedMessages\":\"never\"}")
        XCTAssertEqual(try TelegramPermissions.loadUnsealed(from: files.telegram).savedMessages, "deny", "Telegram's never reads as deny")
        try write("{\"savedMessages\":\"whatever\",\"alwaysAllow\":\"x\"}")
        let odd = try TelegramPermissions.loadUnsealed(from: files.telegram)
        XCTAssertEqual(odd.savedMessages, "deny")
        XCTAssertTrue(odd.alwaysAllow.isEmpty)
    }

    func testTheSealMeetsAndTightensTheNewKeys() throws {
        var a = TelegramPermissions()
        a.savedMessages = "allow"
        a.alwaysAllow = [try XCTUnwrap(TelegramAlwaysRule(action: "send_message", chat: "1", title: "Mom")), try XCTUnwrap(TelegramAlwaysRule(action: "create_group", chat: nil, title: nil))]
        var b = TelegramPermissions()
        b.alwaysAllow = [try XCTUnwrap(TelegramAlwaysRule(action: "send_message", chat: "1", title: nil))]
        let met = a.meet(b)
        XCTAssertEqual(met.savedMessages, "confirm")
        XCTAssertEqual(met.alwaysAllow.map(\.action), ["send_message"])
        XCTAssertTrue(a.strictest().alwaysAllow.isEmpty)
        XCTAssertEqual(a.strictest().savedMessages, "confirm")
        let sealed = try XCTUnwrap(TelegramPermissions(sealObject: a.sealObject))
        XCTAssertEqual(sealed, a)
    }

    func testOpeningThemFromTheCommandLineIsALoosening() throws {
        let current = TelegramPermissions()
        var changed = current
        try changed.apply(["saved-messages", "allow"])
        changed.rememberAlways(try XCTUnwrap(TelegramAlwaysRule(action: "send_message", chat: "1", title: "Mom")))
        XCTAssertEqual(current.loosenings(to: changed), ["Saved Messages: confirm → allow", "always allow send message · Mom"])
        try changed.apply(["forget", "send_message", "1"])
        XCTAssertTrue(changed.alwaysAllow.isEmpty)
        XCTAssertThrowsError(try changed.apply(["saved-messages", "maybe"]))
        XCTAssertTrue(changed.summary.contains("Saved Messages (read, search, forward out): allow"))
    }

    func testOnlyTelegramStoresAnAlwaysAllowAndOnlyOutsideLockdown() throws {
        let rule: [String: Any] = ["action": "send_message", "chat": "1", "title": "Mom"]
        XCTAssertEqual(AlwaysAllowRequest.handle(rule, fromTelegram: false, lockdown: false, files: files, journal: nil).0, 403)
        XCTAssertEqual(AlwaysAllowRequest.handle(rule, fromTelegram: true, lockdown: true, files: files, journal: nil).0, 409)
        XCTAssertEqual(AlwaysAllowRequest.handle(["action": "no_such_action"], fromTelegram: true, lockdown: false, files: files, journal: nil).0, 400)
        XCTAssertEqual(AlwaysAllowRequest.handle(["action": "send_message", "chat": "@mom"], fromTelegram: true, lockdown: false, files: files, journal: nil).0, 400)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.telegram.path), "a refused request writes nothing")

        let (status, body) = AlwaysAllowRequest.handle(rule, fromTelegram: true, lockdown: false, files: files, journal: nil)
        XCTAssertEqual(status, 200)
        let policy = try XCTUnwrap(body["permissions"] as? [String: Any])
        XCTAssertEqual((policy["alwaysAllow"] as? [[String: String]])?.first?["chat"], "1")
        XCTAssertEqual(AlwaysAllowRequest.handle(rule, fromTelegram: true, lockdown: false, files: files, journal: nil).0, 200)
        let stored = try TelegramPermissions.loadUnsealed(from: files.telegram)
        XCTAssertEqual(stored.alwaysAllow.count, 1, "the same choice twice is one rule")
        let mirrored = try TelegramPermissions.loadUnsealed(from: try XCTUnwrap(files.telegramMirror))
        XCTAssertEqual(mirrored.alwaysAllow, stored.alwaysAllow, "the sandboxed Telegram reads the same rule")

        XCTAssertEqual(AlwaysAllowRequest.handle(["savedMessages": "allow"], fromTelegram: true, lockdown: false, files: files, journal: nil).0, 200)
        XCTAssertEqual(try TelegramPermissions.loadUnsealed(from: files.telegram).savedMessages, "allow")
        try TelegramPermissions.change(at: files.telegram) { $0.savedMessages = "deny" }
        XCTAssertEqual(AlwaysAllowRequest.handle(["savedMessages": "allow"], fromTelegram: true, lockdown: false, files: files, journal: nil).0, 200)
        XCTAssertEqual(try TelegramPermissions.loadUnsealed(from: files.telegram).savedMessages, "deny", "an Always allow never opens what the user set to Never")
    }
}

extension TelegramBotConfirmationTests {
    func keyboard(_ call: FakeBotTransport.Call?) -> [[[String: Any]]] {
        return ((call?.parameters["reply_markup"] as? [String: Any])?["inline_keyboard"] as? [[[String: Any]]]) ?? []
    }

    func testTheDeskOffersAlwaysAllowAndAnswersAlwaysToTheApp() throws {
        startTurn()
        let desk = TelegramBotConfirmDesk { ask, onAnswer, onUnposted in self.runner.ask(ask, onAnswer: onAnswer, onUnposted: onUnposted) }
        var reply: (Int, [String: Any])?
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            reply = desk.confirm(["id": "always-0001", "kind": "send_message", "title": "Send as you?", "text": "hello", "action": "Send", "always": "Always allow sending to Mom"])
            finished.signal()
        }
        XCTAssertTrue(waitFor { self.question() != nil })
        let rows = keyboard(question())
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.last?.first?["text"] as? String, "🔓 Always allow sending to Mom")
        let always = try XCTUnwrap(rows.last?.first?["callback_data"] as? String)
        let yes = try XCTUnwrap(rows.first?.first?["callback_data"] as? String)
        XCTAssertTrue(always.hasPrefix("a:"))
        XCTAssertEqual(always.dropFirst(2), yes.dropFirst(2), "one token per question")
        let message = try XCTUnwrap(questionId())
        press(always, from: 7, message: message, update: 70)
        press(always, chat: 7, message: message, update: 71)
        press(always, message: message + 1, update: 72)
        press("a:" + String(repeating: "0", count: 32), message: message, update: 73)
        XCTAssertTrue(waitFor { self.callbackAnswers().count == 3 })
        XCTAssertNil(reply, "a stranger, another chat, another message or a made-up token decides nothing")
        press(always, message: message, update: 74)
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(reply?.1["answer"] as? String, "always")
        XCTAssertTrue(waitFor { self.lastEdit(endsWith: .alwaysHere) })
        press(yes, message: message, update: 75)
        XCTAssertTrue(waitFor { self.callbackAnswers().last == TelegramBotConfirm.expiredAnswer }, "the first answer wins")
    }

    func testTheMacAnswerStillWinsOverALaterAlwaysTap() throws {
        startTurn()
        let desk = TelegramBotConfirmDesk { ask, onAnswer, onUnposted in self.runner.ask(ask, onAnswer: onAnswer, onUnposted: onUnposted) }
        var reply: (Int, [String: Any])?
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            reply = desk.confirm(["id": "always-0002", "kind": "send_message", "title": "Send as you?", "text": "hello", "action": "Send", "always": "Always allow sending to Mom"])
            finished.signal()
        }
        XCTAssertTrue(waitFor { self.question() != nil })
        let always = try XCTUnwrap(keyboard(question()).last?.first?["callback_data"] as? String)
        XCTAssertTrue(waitFor { desk.resolve(["id": "always-0002", "approved": false]).1["ok"] as? Bool == true })
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(reply?.1["answer"] as? String, "mac")
        press(always, message: try XCTUnwrap(questionId()), update: 80)
        XCTAssertTrue(waitFor { self.callbackAnswers().last == TelegramBotConfirm.expiredAnswer })
        XCTAssertFalse(edits().contains { $0.hasSuffix(TelegramBotConfirm.Outcome.alwaysHere.line) })
    }

    func testAQuestionWithoutAnAlwaysOfferShowsTheReasonAndNoAlwaysButton() throws {
        startTurn()
        let desk = TelegramBotConfirmDesk { ask, onAnswer, onUnposted in self.runner.ask(ask, onAnswer: onAnswer, onUnposted: onUnposted) }
        var reply: (Int, [String: Any])?
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            reply = desk.confirm(["id": "always-0003", "kind": "send_message", "title": "Send as you?", "text": "hello", "action": "Send", "once": "Asked every time: this request follows content from outside the conversation."])
            finished.signal()
        }
        XCTAssertTrue(waitFor { self.question() != nil })
        XCTAssertEqual(keyboard(question()).count, 1)
        XCTAssertTrue((question()?.parameters["text"] as? String ?? "").contains("Asked every time"))
        let token = String(try XCTUnwrap(buttons(question()).first?["callback_data"] as? String).dropFirst(2))
        press("a:" + token, message: try XCTUnwrap(questionId()), update: 90)
        XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(reply?.1["answer"] as? String, "approved", "a forged always press counts only as a one-time allow")
    }

    func testMacScriptQuestionsCanBeAlwaysAllowedFromTheBot() throws {
        startTurn()
        var answers: [TelegramBotConfirm.Answer] = []
        let ask = TelegramBotAsk(kind: "gmail-send", title: "Send this email from Gmail?", text: "", action: "Allow once", always: "Always allow")
        XCTAssertNotNil(runner.ask(ask) { answers.append($0); return true })
        XCTAssertTrue(waitFor { self.question() != nil })
        let always = try XCTUnwrap(keyboard(question()).last?.first?["callback_data"] as? String)
        press(always, message: try XCTUnwrap(questionId()), update: 95)
        XCTAssertTrue(waitFor { answers == [.always] })
        XCTAssertEqual(TelegramBotConfirm.parse(always)?.answer, .always)
    }
}
