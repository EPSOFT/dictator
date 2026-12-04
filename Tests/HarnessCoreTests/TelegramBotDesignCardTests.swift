import XCTest
@testable import HarnessCore

final class TelegramBotDesignCardTests: XCTestCase {
    let token = "123456789:AAEexampleexampleexampleexample_-x"
    var root: URL!
    var transport: FakeBotTransport!
    var runner: TelegramBotRunner!
    let lock = NSLock()
    var pressed: [(action: String, screen: String)] = []

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("telegram-bot-design-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        transport = FakeBotTransport()
        let secrets = MemoryBotSecrets()
        secrets.storedToken = token
        secrets.storedOwner = TelegramBotOwner(userId: 42, chatId: 42, name: "Owner", username: "owner", paired: Date())
        runner = TelegramBotRunner(secrets: secrets, transport: transport, url: root.appendingPathComponent("telegram-bot.json"), journal: Journal(url: nil), backoff: TelegramBotBackoff(base: 0.05, cap: 0.2), pollTimeout: 1)
        let changes = DesignChanges()
        runner.ask = { _, _ in
            changes.note(DesignChange(chat: TelegramBotRunner.chat, screen: "settings.archive", title: "Archive", summary: "bigger footer", version: 2, versions: 3, canUndo: true, canRedo: false))
            return .success("Done.")
        }
        runner.designChange = { changes.take(chat: $0) }
        runner.designHistory = { [weak self] action, screen in
            self?.lock.lock()
            self?.pressed.append((action, screen))
            self?.lock.unlock()
            return .success(["version": action == "loom_goto" ? 0 : 1, "versions": 3, "canUndo": action == "loom_redo", "canRedo": true])
        }
    }

    override func tearDown() {
        runner.shutdown()
        try? FileManager.default.removeItem(at: root)
    }

    func card() -> FakeBotTransport.Call? {
        return transport.snapshot().last { $0.method == "sendMessage" && $0.parameters["reply_markup"] != nil }
    }

    func buttons(_ call: FakeBotTransport.Call?) -> [[String: Any]] {
        return ((call?.parameters["reply_markup"] as? [String: Any])?["inline_keyboard"] as? [[[String: Any]]])?.first ?? []
    }

    func press(_ data: String, from user: Int64 = 42, message: Int64, update: Int64) {
        let query: [String: Any] = ["id": "q\(update)", "from": ["id": user, "is_bot": false, "first_name": "X"], "chat_instance": "c", "data": data, "message": ["message_id": message, "chat": ["id": 42, "type": "private"], "date": 0]]
        transport.push(.success([["update_id": update, "callback_query": query]]))
    }

    var actions: [String] {
        lock.lock()
        defer { lock.unlock() }
        return pressed.map(\.action)
    }

    func testADesignChangeFromTheBotGetsUndoRedoAndOriginalButtons() throws {
        runner.setEnabled(true)
        XCTAssertTrue(transport.wait { $0.contains { $0.method == "getUpdates" } })
        transport.push(.success([BotUpdates.message(1, text: "сделай подпись крупнее")]))
        XCTAssertTrue(transport.wait { calls in calls.contains { $0.method == "sendMessage" && $0.parameters["reply_markup"] != nil } })
        let posted = try XCTUnwrap(card())
        XCTAssertTrue((posted.parameters["text"] as? String ?? "").contains("bigger footer"))
        XCTAssertTrue((posted.parameters["text"] as? String ?? "").contains("Archive"))
        let row = buttons(posted)
        XCTAssertEqual(row.count, 2, "undo and original; nothing to redo yet")
        let undo = try XCTUnwrap(row.first?["callback_data"] as? String)
        XCTAssertEqual(TelegramBotDesignButton.parse(undo)?.step, .undo)
        XCTAssertLessThanOrEqual(undo.utf8.count, 64)
        let message = Int64(100 + transport.snapshot().filter { $0.method == "sendMessage" || $0.method == "sendRichMessage" }.count)
        press(undo, from: 7, message: message, update: 50)
        press(undo, message: message, update: 51)
        XCTAssertTrue(transport.wait { $0.contains { $0.method == "editMessageText" } })
        XCTAssertEqual(actions, ["loom_undo"], "only the owner's press counts")
        XCTAssertFalse(transport.snapshot().contains { $0.parameters["callback_query_id"] as? String == "q50" && $0.method == "answerCallbackQuery" && $0.parameters["text"] as? String == TelegramBotDesignButton.Step.undo.done })
        XCTAssertEqual(pressed.first?.screen, "settings.archive")
        let edited = try XCTUnwrap(transport.snapshot().last { $0.method == "editMessageText" })
        XCTAssertEqual(buttons(edited).compactMap { TelegramBotDesignButton.parse($0["callback_data"] as? String ?? "")?.step }, [.redo, .original], "after an undo the card offers redo")
        let original = try XCTUnwrap(buttons(edited).last?["callback_data"] as? String)
        press(original, message: message, update: 52)
        XCTAssertTrue(transport.wait { calls in calls.filter { $0.method == "editMessageText" }.count == 2 })
        XCTAssertEqual(actions, ["loom_undo", "loom_goto"])
        let last = try XCTUnwrap(transport.snapshot().last { $0.method == "editMessageText" })
        XCTAssertTrue((last.parameters["text"] as? String ?? "").contains(CoreL10n.tr("telegramBotDesign.original")))
        press(original, message: 999, update: 53)
        XCTAssertTrue(transport.wait { $0.contains { $0.parameters["callback_query_id"] as? String == "q53" } })
        XCTAssertEqual(actions.count, 2, "a press on another message does nothing")
    }

    func testCallbackDataIsStrict() {
        let token = TelegramBotConfirm.token()
        XCTAssertEqual(TelegramBotDesignButton.parse("d:r:" + token), TelegramBotDesignButton(step: .redo, token: token))
        XCTAssertNil(TelegramBotDesignButton.parse("d:x:" + token))
        XCTAssertNil(TelegramBotDesignButton.parse("d:u:" + token.dropLast()))
        XCTAssertNil(TelegramBotDesignButton.parse("y:" + token))
        XCTAssertNil(TelegramBotConfirm.parse("d:u:" + token), "design buttons don't look like confirmations")
    }
}
