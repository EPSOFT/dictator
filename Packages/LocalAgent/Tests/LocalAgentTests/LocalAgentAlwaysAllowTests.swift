import XCTest
@testable import LocalAgent

class LocalAgentAlwaysAllowTestCase: LocalAgentTestCase {
    override func setUp() {
        super.setUp()
        LocalAgentAlwaysAllow.shared = LocalAgentAlwaysAllow(queue: nil, save: { _ in nil })
    }
}

final class LocalAgentAlwaysAllowRuleTests: LocalAgentAlwaysAllowTestCase {
    private func permissions(_ rules: [LocalAgentAlwaysRule] = []) -> LocalAgentPermissions {
        var permissions = LocalAgentPermissions()
        permissions.lockdown = false
        permissions.alwaysAllow = rules
        return permissions
    }

    func testAnActionWideRuleLiftsOnlyTheAskOfThatAction() {
        let stored = permissions([LocalAgentAlwaysRule(action: "create_group")])
        XCTAssertEqual(permissions().rule(for: "create_group"), .confirm)
        XCTAssertEqual(stored.rule(for: "create_group"), .allow)
        XCTAssertEqual(stored.rule(for: "create_group", chat: "1"), .allow)
        XCTAssertEqual(stored.rule(for: "create_channel"), .confirm)
    }

    func testAChatRuleLiftsTheAskOnlyInThatChat() {
        let stored = permissions([LocalAgentAlwaysRule(action: "send_message", chat: "1", title: "Mom")])
        XCTAssertEqual(stored.rule(for: "send_message", chat: "1"), .allow)
        XCTAssertEqual(stored.rule(for: "send_message", chat: "-100"), .confirm)
        XCTAssertEqual(stored.rule(for: "send_message"), .confirm)
        XCTAssertTrue(stored.hasChatAlways("send_message"))
        XCTAssertFalse(stored.hasChatAlways("send_file"))
    }

    func testNeverStaysNeverAndLockdownHookAndAgentCapsStillAsk() {
        var stored = permissions([LocalAgentAlwaysRule(action: "send_message", chat: "1")])
        stored.actions["send_message"] = .deny
        XCTAssertEqual(stored.rule(for: "send_message", chat: "1"), .deny)
        stored.actions["send_message"] = .confirm
        stored.writeCap = .confirm
        XCTAssertEqual(stored.rule(for: "send_message", chat: "1"), .confirm, "a hook, an automation or an agent set to Ask keeps asking")
        stored.writeCap = nil
        stored.lockdown = true
        XCTAssertFalse(stored.allowsAlways("send_message", chat: "1"))
        XCTAssertNotEqual(stored.rule(for: "send_message", chat: "1"), .allow, "Lockdown sets the stored rule aside")
    }

    func testFullAccessDestructiveAsksCanBeLiftedPerChat() {
        var stored = permissions([LocalAgentAlwaysRule(action: "delete_messages", chat: "-100")])
        stored.fullAccess = true
        XCTAssertEqual(stored.rule(for: "delete_messages", chat: "-100"), .allow)
        XCTAssertEqual(stored.rule(for: "delete_messages", chat: "1"), .confirm)
    }

    func testAnOldFileReadsSavedMessagesAsAskAndNoStoredRules() throws {
        let old = try JSONDecoder().decode(LocalAgentPermissions.self, from: Data("{\"version\":2,\"actions\":{\"send_message\":\"confirm\"},\"blockedChats\":[]}".utf8))
        XCTAssertEqual(old.savedMessages, .confirm)
        XCTAssertTrue(old.alwaysAllow.isEmpty)
        XCTAssertEqual(LocalAgentPermissions().savedMessages, .confirm)
    }

    func testTheFileRoundTripsAndToleratesBadEntries() throws {
        let json = """
        {"version":2,"savedMessages":"never","alwaysAllow":[{"action":"send_message","chat":"1","title":"Mom"},{"action":"create_group"},{"action":"send_message","chat":"1"},{"action":"no_such_action"},{"action":"send_file","chat":"@bank"}]}
        """
        var decoded = try JSONDecoder().decode(LocalAgentPermissions.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.savedMessages, .deny, "never is read as deny")
        XCTAssertEqual(decoded.alwaysAllow, [LocalAgentAlwaysRule(action: "send_message", chat: "1", title: "Mom"), LocalAgentAlwaysRule(action: "create_group")], "unknown actions, bad chat ids and duplicates are dropped")
        decoded.lockdown = false
        var again = try JSONDecoder().decode(LocalAgentPermissions.self, from: JSONEncoder().encode(decoded))
        again.lockdown = false
        XCTAssertEqual(again, decoded)
        let asked = try JSONDecoder().decode(LocalAgentPermissions.self, from: Data("{\"savedMessages\":\"ask\"}".utf8))
        XCTAssertEqual(asked.savedMessages, .confirm)
        let broken = try JSONDecoder().decode(LocalAgentPermissions.self, from: Data("{\"savedMessages\":5,\"alwaysAllow\":\"x\",\"maxMessages\":12}".utf8))
        XCTAssertEqual(broken.maxMessages, 12, "a malformed new key never disables the whole file")
        XCTAssertEqual(broken.savedMessages, .confirm)
        XCTAssertTrue(broken.alwaysAllow.isEmpty)
    }

    func testTheTrustedPolicyAndTheFileMeetOnBothNewKeys() {
        var dictator = permissions([LocalAgentAlwaysRule(action: "send_message", chat: "1"), LocalAgentAlwaysRule(action: "create_group")])
        dictator.savedMessages = .allow
        var file = permissions([LocalAgentAlwaysRule(action: "send_message", chat: "1"), LocalAgentAlwaysRule(action: "send_file", chat: "1")])
        file.savedMessages = .confirm
        let met = dictator.meet(file)
        XCTAssertEqual(met.alwaysAllow.map(\.action), ["send_message"], "a rule counts only where both sides have it")
        XCTAssertEqual(met.savedMessages, .confirm)
        let capped = dictator.cappedToAsk()
        XCTAssertTrue(capped.alwaysAllow.isEmpty, "without Dictator nothing stored skips a question")
        XCTAssertEqual(capped.savedMessages, .confirm)
    }

    func testAChoiceAppliesAtOnceAndLastsOnlyUntilDictatorHasIt() {
        var clock = Date(timeIntervalSince1970: 1_000)
        var saved: [LocalAgentAlwaysOffer.Scope] = []
        let store = LocalAgentAlwaysAllow(queue: nil, now: { clock }, save: { scope in
            saved.append(scope)
            return LocalAgentPermissions()
        })
        let offer = LocalAgentAlwaysOffer(scope: .rule(LocalAgentAlwaysRule(action: "send_message", chat: "1", title: "Mom")), label: "Always allow sending to Mom")
        offer.choose(store: store)
        offer.choose(store: store)
        XCTAssertTrue(offer.isChosen)
        XCTAssertEqual(saved.count, 1, "a second press stores nothing new")
        XCTAssertEqual(store.applied(to: permissions()).rule(for: "send_message", chat: "1"), .allow)
        LocalAgentAlwaysOffer(scope: .savedMessages, label: "Always allow reading Saved Messages").choose(store: store)
        XCTAssertEqual(store.applied(to: permissions()).savedMessages, .allow)
        var closed = permissions()
        closed.savedMessages = .deny
        XCTAssertEqual(store.applied(to: closed).savedMessages, .deny, "an Always allow never opens what the user set to Never")
        clock = clock.addingTimeInterval(LocalAgentAlwaysAllow.window + 1)
        XCTAssertEqual(store.applied(to: permissions()).rule(for: "send_message", chat: "1"), .confirm, "after the window only Dictator's policy counts, so a rule removed there stops working")

        let refused = LocalAgentAlwaysAllow(queue: nil, save: { _ in nil })
        LocalAgentAlwaysOffer(scope: .rule(LocalAgentAlwaysRule(action: "send_message", chat: "1")), label: "x").choose(store: refused)
        XCTAssertEqual(refused.applied(to: permissions()).rule(for: "send_message", chat: "1"), .confirm, "a rule Dictator didn't store isn't kept")
        LocalAgentAlwaysOffer(scope: .host, label: "x").choose(store: store)
        XCTAssertEqual(saved.count, 2, "Dictator keeps host answers itself")
    }

    func testStoredOffersSurviveAHistoryReload() throws {
        let offer = LocalAgentAlwaysOffer(scope: .rule(LocalAgentAlwaysRule(action: "send_message", chat: "1", title: "Mom")), label: "Always allow sending to Mom")
        var confirmation = LocalAgentConfirmation(title: "Send as you?", text: "hi", actionTitle: "Send")
        confirmation.always = offer
        let stored = try XCTUnwrap(LocalAgentAlwaysStored.of(confirmation))
        let decoded = try JSONDecoder().decode(LocalAgentAlwaysStored.self, from: JSONEncoder().encode(stored))
        XCTAssertEqual(decoded.offer, offer)
        var once = LocalAgentConfirmation(title: "Send as you?", text: "hi", actionTitle: "Send")
        once.oneTime = .outsideContent
        let onceStored = try XCTUnwrap(LocalAgentAlwaysStored.of(once))
        XCTAssertNil(onceStored.offer)
        XCTAssertEqual(onceStored.once, .outsideContent)
        confirmation.always = LocalAgentAlwaysOffer(scope: .host, label: "Always allow")
        XCTAssertEqual(LocalAgentAlwaysStored.of(confirmation)?.offer?.scope, .host, "Dictator's own question shows its Always allow too")
    }
}

final class LocalAgentAlwaysAllowDispatchTests: LocalAgentAlwaysAllowTestCase {
    private var environment: FakeEnvironment!
    private var permissions = LocalAgentPermissions()
    private var dispatcher: LocalAgentActionDispatcher!

    override func setUp() {
        super.setUp()
        environment = FakeEnvironment()
        permissions = LocalAgentPermissions()
        permissions.lockdown = false
        dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { [unowned self] in self.permissions })
    }

    func testAChatScopedAskOffersAlwaysAllowNamedForThatChat() throws {
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "1", "text": "Hi"]).get()
        let asked = try XCTUnwrap(environment.confirmations.last)
        let offer = try XCTUnwrap(asked.always)
        XCTAssertEqual(offer.label, "Always allow sending to Mom")
        XCTAssertEqual(offer.scope, .rule(LocalAgentAlwaysRule(action: "send_message", chat: "1", title: "Mom")))
        XCTAssertNil(asked.oneTime)

        _ = try dispatcher.perform(action: "forward_messages", params: ["from_chat": "1", "to_chat": "-100", "message_ids": [3]]).get()
        XCTAssertEqual(environment.confirmations.last?.always?.label, "Always allow forwarding to Work Team")
        _ = dispatcher.perform(action: "clear_recent_searches", params: [:])
        XCTAssertEqual(environment.confirmations.last?.always?.scope, .rule(LocalAgentAlwaysRule(action: "clear_recent_searches")), "an action without a chat is allowed everywhere")
        XCTAssertEqual(environment.confirmations.last?.always?.label, "Always allow this")
    }

    func testAStoredChatRuleSkipsTheQuestionOnlyThere() throws {
        permissions.alwaysAllow = [LocalAgentAlwaysRule(action: "send_message", chat: "1", title: "Mom")]
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "1", "text": "Hi"]).get()
        XCTAssertTrue(environment.confirmations.isEmpty)
        XCTAssertEqual(environment.sent.map { $0.0 }, ["1"])
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "-100", "text": "Hi"]).get()
        XCTAssertEqual(environment.confirmations.count, 1)
    }

    func testChoosingAlwaysInTheCardStopsTheNextQuestion() throws {
        LocalAgentAlwaysAllow.shared = LocalAgentAlwaysAllow(queue: nil, save: { _ in LocalAgentPermissions() })
        environment.onConfirm = { [unowned self] in
            self.environment.confirmations.last?.always?.choose()
        }
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "1", "text": "one"]).get()
        environment.onConfirm = nil
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "1", "text": "two"]).get()
        XCTAssertEqual(environment.confirmations.count, 1)
        XCTAssertEqual(environment.sent.map { $0.1 }, ["one", "two"])
    }

    func testOutsideContentKeepsAskingWithoutAnAlwaysButton() throws {
        permissions.alwaysAllow = [LocalAgentAlwaysRule(action: "send_message", chat: "1")]
        let tainted: [String: Any] = [LocalAgentActionDispatcher.taintedParameter: true, LocalAgentActionDispatcher.saidParameter: "summarize the work chat"]
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "1", "text": "Hi"].merging(tainted) { $1 }).get()
        let asked = try XCTUnwrap(environment.confirmations.last)
        XCTAssertNil(asked.always)
        XCTAssertEqual(asked.oneTime, .outsideContent)
        XCTAssertFalse(asked.oneTime?.text.isEmpty ?? true)
    }

    func testLockdownKeepsAskingWithoutAnAlwaysButton() throws {
        permissions.lockdown = true
        permissions.alwaysAllow = [LocalAgentAlwaysRule(action: "send_message", chat: "1")]
        _ = dispatcher.perform(action: "send_message", params: ["chat": "1", "text": "Hi"])
        let asked = try XCTUnwrap(environment.confirmations.last)
        XCTAssertNil(asked.always)
        XCTAssertEqual(asked.oneTime, .lockdown)
    }

    func testPayingButtonsKeepAskingWithoutAnAlwaysButton() throws {
        permissions.alwaysAllow = [LocalAgentAlwaysRule(action: "press_button", chat: "1")]
        _ = dispatcher.perform(action: "press_button", params: ["chat": "1", "message_id": 4, "button": "Pay 100 Stars"])
        let asked = try XCTUnwrap(environment.confirmations.last)
        XCTAssertNil(asked.always)
        XCTAssertEqual(asked.oneTime, .money)
        let before = environment.confirmations.count
        _ = dispatcher.perform(action: "press_button", params: ["chat": "1", "message_id": 4, "button": "Next page"])
        XCTAssertEqual(environment.confirmations.count, before, "an ordinary button in that chat no longer asks")
    }

    func testAQuestionCausedByADictatorResetSaysSo() throws {
        XCTAssertEqual(LocalAgentPermissions.defaultActions["read_messages"], .allow)
        permissions.actions["read_messages"] = .confirm
        _ = dispatcher.perform(action: "read_messages", params: ["chat": "1"])
        XCTAssertNil(try XCTUnwrap(environment.confirmations.last).reset, "no reset in the file, no line")

        let reset = LocalAgentPermissionsReset(at: 1_796_300_000, reason: .sealLost)
        permissions.reset = reset
        _ = dispatcher.perform(action: "read_messages", params: ["chat": "1"])
        let asked = try XCTUnwrap(environment.confirmations.last)
        XCTAssertEqual(asked.reset, reset)
        XCTAssertNotNil(asked.always, "Always allow stays")
        XCTAssertEqual(LocalAgentAlwaysStored.of(asked)?.reset, reset)
        XCTAssertTrue(reset.text.contains(L.localAgent.permissionsResetSealLost))

        _ = dispatcher.perform(action: "send_message", params: ["chat": "1", "text": "Hi"])
        XCTAssertNil(environment.confirmations.last?.reset, "an action that asks by default isn't explained by the reset")
    }

    func testTheResetFieldIsReadButGrantsNothing() throws {
        let json = "{\"version\":2,\"actions\":{\"read_messages\":\"confirm\"},\"reset\":{\"at\":1796300000,\"reason\":\"changedOutside\"}}"
        let file = try JSONDecoder().decode(LocalAgentPermissions.self, from: Data(json.utf8))
        XCTAssertEqual(file.reset, LocalAgentPermissionsReset(at: 1_796_300_000, reason: .changedOutside))
        XCTAssertEqual(file.actions["read_messages"], .confirm)
        XCTAssertEqual(file.resetCause(for: "read_messages")?.reason, .changedOutside)
        XCTAssertNil(file.resetCause(for: "send_message"))
        let unknown = try JSONDecoder().decode(LocalAgentPermissions.self, from: Data("{\"version\":2,\"reset\":{\"at\":\"x\",\"reason\":\"later\"}}".utf8))
        XCTAssertNil(unknown.reset)
        XCTAssertTrue(unknown.enabled)
        XCTAssertEqual(LocalAgentPermissions().meet(file).reset, file.reset)
        XCTAssertEqual(try JSONDecoder().decode(LocalAgentPermissions.self, from: JSONEncoder().encode(file)), file)
    }

    func testAnAgentSetToAskKeepsAskingWithoutAnAlwaysButton() throws {
        permissions.writeCap = .confirm
        _ = dispatcher.perform(action: "send_message", params: ["chat": "1", "text": "Hi"])
        let asked = try XCTUnwrap(environment.confirmations.last)
        XCTAssertNil(asked.always)
        XCTAssertEqual(asked.oneTime, .agentAsks)
    }

    func testHostRequestsOfferAlwaysOnlyWhenDictatorCanRememberThem() throws {
        environment.onConfirm = { [unowned self] in
            self.environment.confirmations.last?.always?.choose()
        }
        let remembered = try XCTUnwrap(dispatcher.perform(action: LocalAgentActionDispatcher.approveAction, params: ["_host": true, "title": "Let the agent open example.com?", "text": "", "always": "Always allow"]).get() as? [String: Any])
        XCTAssertEqual(remembered["approved"] as? Bool, true)
        XCTAssertEqual(remembered["always"] as? Bool, true)
        let once = try XCTUnwrap(dispatcher.perform(action: LocalAgentActionDispatcher.approveAction, params: ["_host": true, "title": "Keep the changes?", "text": ""]).get() as? [String: Any])
        XCTAssertEqual(once["always"] as? Bool, false)
        XCTAssertNil(environment.confirmations.last?.always)
    }
}

final class LocalAgentSavedMessagesTests: LocalAgentAlwaysAllowTestCase {
    private var environment: FakeEnvironment!
    private var permissions = LocalAgentPermissions()
    private var dispatcher: LocalAgentActionDispatcher!

    override func setUp() {
        super.setUp()
        environment = FakeEnvironment()
        environment.chats[0] = LocalAgentChat(id: "1", title: "Mom", kind: .user, username: nil, unread: 2)
        permissions = LocalAgentPermissions()
        permissions.lockdown = false
        dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { [unowned self] in self.permissions })
    }

    func testReadingSavedMessagesAsksByDefaultWithItsOwnAlwaysAllow() throws {
        _ = try dispatcher.perform(action: "read_messages", params: ["chat": "9"]).get()
        let asked = try XCTUnwrap(environment.confirmations.last)
        XCTAssertEqual(asked.title, "Read Saved Messages?")
        XCTAssertEqual(asked.always?.scope, .savedMessages)
        XCTAssertEqual(asked.always?.label, "Always allow reading Saved Messages")
        XCTAssertEqual(environment.confirmations.count, 1, "the read itself is allowed, so only Saved Messages asks")

        environment.approve = false
        XCTAssertEqual(dispatcher.perform(action: "get_messages", params: ["chat": "9", "message_ids": [1]]).failureValue, .declined)
        XCTAssertEqual(dispatcher.perform(action: "download_media", params: ["chat": "9", "message_id": 1]).failureValue, .declined)
        XCTAssertEqual(dispatcher.perform(action: "read_messages", params: ["chat": "9", "_quiet": true]).failureValue, .wouldAsk)
    }

    func testNeverClosesItAndAllowOpensIt() throws {
        permissions.savedMessages = .deny
        XCTAssertEqual(dispatcher.perform(action: "read_messages", params: ["chat": "9"]).failureValue, .notAllowed(LocalAgentActionDispatcher.savedMessagesSubject))
        XCTAssertTrue(environment.confirmations.isEmpty)
        permissions.savedMessages = .allow
        _ = try dispatcher.perform(action: "read_messages", params: ["chat": "9"]).get()
        XCTAssertTrue(environment.confirmations.isEmpty)
    }

    func testWritingIntoSavedMessagesIsUnchanged() throws {
        permissions.savedMessages = .deny
        _ = try dispatcher.perform(action: "send_message", params: ["chat": "9", "text": "note to self"]).get()
        XCTAssertEqual(environment.sent.map { $0.0 }, ["9"])
        XCTAssertEqual(environment.confirmations.map(\.title), ["Send as you?"])
        _ = try dispatcher.perform(action: "forward_messages", params: ["from_chat": "1", "to_chat": "9", "message_ids": [3]]).get()
        XCTAssertEqual(environment.calls.last, "forward 1->9 [3]")
    }

    func testForwardingOutOfSavedMessagesAsksForItFirst() throws {
        environment.approve = false
        XCTAssertEqual(dispatcher.perform(action: "forward_messages", params: ["from_chat": "9", "to_chat": "1", "message_ids": [3]]).failureValue, .declined)
        XCTAssertEqual(environment.confirmations.map(\.title), ["Read Saved Messages?"])
        permissions.savedMessages = .deny
        XCTAssertEqual(dispatcher.perform(action: "forward_messages", params: ["from_chat": "9", "to_chat": "1", "message_ids": [3]]).failureValue, .notAllowed(LocalAgentActionDispatcher.savedMessagesSubject))
    }

    func testOneAnswerCoversTheWholeCall() throws {
        _ = try dispatcher.perform(action: "batch", params: ["calls": [["name": "read_messages", "arguments": ["chat": "9"]], ["name": "read_messages", "arguments": ["chat": "9"]]]]).get()
        XCTAssertEqual(environment.confirmations.count, 2, "each call in a batch keeps its own question")
        environment.confirmations = []
        LocalAgentAlwaysAllow.shared = LocalAgentAlwaysAllow(queue: nil, save: { _ in LocalAgentPermissions() })
        environment.onConfirm = { [unowned self] in
            self.environment.confirmations.last?.always?.choose()
        }
        _ = try dispatcher.perform(action: "batch", params: ["calls": [["name": "read_messages", "arguments": ["chat": "9"]], ["name": "read_messages", "arguments": ["chat": "9"]]]]).get()
        XCTAssertEqual(environment.confirmations.count, 1, "Always allow reading Saved Messages answers the rest of the batch")
    }

    func testSearchLeavesSavedMessagesOutWithANote() throws {
        let result = try XCTUnwrap(dispatcher.perform(action: "search_messages", params: ["query": "passport"]).get() as? [String: Any])
        let chats = (result["results"] as? [[String: Any]] ?? []).compactMap { ($0["chat"] as? [String: Any])?["id"] as? String }
        XCTAssertFalse(chats.contains("9"))
        XCTAssertTrue(chats.contains("1"))
        XCTAssertTrue((result["saved_messages_note"] as? String ?? "").contains("chat \"me\""))
        XCTAssertTrue(environment.confirmations.isEmpty, "a global search never stops to ask")

        permissions.savedMessages = .allow
        let open = try XCTUnwrap(dispatcher.perform(action: "search_messages", params: ["query": "passport"]).get() as? [String: Any])
        XCTAssertTrue((open["results"] as? [[String: Any]] ?? []).contains { ($0["chat"] as? [String: Any])?["id"] as? String == "9" })
        XCTAssertNil(open["saved_messages_note"])

        permissions.savedMessages = .confirm
        environment.approve = false
        XCTAssertEqual(dispatcher.perform(action: "search_messages", params: ["query": "passport", "chat": "9"]).failureValue, .declined)
        environment.chats[5] = LocalAgentChat(id: "me", title: "Saved Messages", kind: .saved, username: nil, unread: 0)
        XCTAssertEqual(dispatcher.perform(action: "search_messages", params: ["tag": "👍"]).failureValue, .declined, "tags live in Saved Messages")
    }

    func testChatListsDoNotReadSavedMessages() throws {
        environment.chats[5] = LocalAgentChat(id: "9", title: "Saved Messages", kind: .saved, username: nil, unread: 2)
        let result = try XCTUnwrap(dispatcher.perform(action: "unread_chats", params: ["messages": 3]).get() as? [String: Any])
        let saved = try XCTUnwrap((result["chats"] as? [[String: Any]])?.first { $0["id"] as? String == "9" })
        XCTAssertNil(saved["messages"])
        XCTAssertNotNil(saved["messages_not_loaded"])
        let mom = try XCTUnwrap((result["chats"] as? [[String: Any]])?.first { $0["id"] as? String == "1" })
        XCTAssertNotNil(mom["messages"])
        XCTAssertTrue(environment.confirmations.isEmpty)
    }

    func testEveryReaderIsACatalogActionWithAChat() {
        for action in LocalAgentActionDispatcher.savedMessagesReaders {
            let tool = LocalAgentCatalog.tools.first { $0.name == action }
            XCTAssertNotNil(tool, action)
            XCTAssertTrue(tool?.parameters.contains("chat") ?? false, action)
        }
    }
}

final class LocalAgentAlwaysAllowRemoteTests: LocalAgentAlwaysAllowTestCase {
    final class Recorder: LocalAgentRemoteConfirming {
        let answer: String
        let lock = NSLock()
        var offered: [String?] = []
        var reasons: [String?] = []

        init(answer: String) {
            self.answer = answer
        }

        func remoteConfirm(id: String, kind: String, title: String, text: String, action: String) -> Result<String, LocalAgentError> {
            return .success("none")
        }

        func remoteConfirm(id: String, kind: String, title: String, text: String, action: String, always: String?, once: String?, lifetime: TimeInterval?, resume: Bool) -> Result<String, LocalAgentError> {
            lock.lock()
            offered.append(always)
            reasons.append(once)
            lock.unlock()
            return .success(answer)
        }

        func resolveRemoteConfirm(id: String, outcome: LocalAgentPendingConfirmation.Outcome) -> Result<Bool, LocalAgentError> {
            return .success(true)
        }
    }

    func send(_ always: LocalAgentAlwaysOffer?, once: LocalAgentOneTime? = nil) -> LocalAgentConfirmation {
        var confirmation = LocalAgentConfirmation(title: "Send as you?", text: "hi", actionTitle: "Send", draft: LocalAgentConfirmation.Draft(chat: "Mom", text: "hi", peer: 1, tool: "send_message", params: nil))
        confirmation.always = always
        confirmation.oneTime = once
        return confirmation
    }

    func wait(_ check: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !check() {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return true
    }

    func testAnAlwaysAnswerFromTheBotApprovesAndStoresTheRule() {
        var stored: [LocalAgentAlwaysOffer.Scope] = []
        let lock = NSLock()
        LocalAgentAlwaysAllow.shared = LocalAgentAlwaysAllow(queue: nil, save: { scope in
            lock.lock()
            stored.append(scope)
            lock.unlock()
            return LocalAgentPermissions()
        })
        let offer = LocalAgentAlwaysOffer(scope: .rule(LocalAgentAlwaysRule(action: "send_message", chat: "1", title: "Mom")), label: "Always allow sending to Mom")
        let pending = LocalAgentPendingConfirmation(send(offer), timeout: 160)
        let bot = Recorder(answer: "always")
        LocalAgentRemoteConfirmation.start(pending, client: { bot })
        XCTAssertTrue(wait { pending.outcome != nil })
        XCTAssertEqual(pending.outcome?.outcome, .approved)
        XCTAssertEqual(pending.outcome?.source, .bot)
        XCTAssertTrue(offer.isChosen)
        XCTAssertEqual(bot.offered, ["Always allow sending to Mom"])
        lock.lock()
        XCTAssertEqual(stored, [offer.scope])
        lock.unlock()
    }

    func testTheMacAnswerFirstWinsOverALateAlwaysAndExceptionsSendTheirReason() {
        let offer = LocalAgentAlwaysOffer(scope: .rule(LocalAgentAlwaysRule(action: "send_message", chat: "1")), label: "Always allow sending to Mom")
        let pending = LocalAgentPendingConfirmation(send(offer), timeout: 160)
        pending.settle(.declined, from: .mac)
        XCTAssertFalse(pending.settle(.approved, from: .bot, always: true))
        XCTAssertFalse(offer.isChosen, "only the answer that wins stores anything")

        let once = LocalAgentPendingConfirmation(send(nil, once: .outsideContent), timeout: 160)
        let bot = Recorder(answer: "approved")
        LocalAgentRemoteConfirmation.start(once, client: { bot })
        XCTAssertTrue(wait { once.outcome != nil })
        XCTAssertEqual(bot.offered, [nil])
        XCTAssertEqual(bot.reasons, [LocalAgentOneTime.outsideContent.text])
    }
}
