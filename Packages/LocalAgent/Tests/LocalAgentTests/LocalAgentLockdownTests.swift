import XCTest
@testable import LockdownMode
@testable import LocalAgent

final class LocalAgentLockdownTests: LocalAgentTestCase {
    func testDestructiveConfirmationUsesTheEffectiveLockdownRule() throws {
        let suite = "LocalAgentLockdownTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previousDefaults = LockdownMode.defaults
        LockdownMode.defaults = defaults
        defer {
            defaults.removePersistentDomain(forName: suite)
            LockdownMode.defaults = previousDefaults
        }

        let environment = FakeEnvironment()
        environment.approve = false
        let dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { LocalAgentPermissions(fullAccess: true) })
        let params: [String: Any] = ["chat": "1", "message_ids": [3]]

        XCTAssertEqual(dispatcher.perform(action: "delete_messages", params: params).failureValue, .declined)
        let unlocked = try XCTUnwrap(environment.confirmations.last)
        XCTAssertNil(unlocked.oneTime)
        XCTAssertEqual(unlocked.always?.label, "Always allow this in Mom")

        LockdownMode.isEnabled = true
        XCTAssertEqual(dispatcher.perform(action: "delete_messages", params: params).failureValue, .declined)
        let locked = try XCTUnwrap(environment.confirmations.last)
        XCTAssertEqual(locked.oneTime?.text, "Asked every time while Lockdown Mode is on.")
        XCTAssertNil(locked.always)

        LockdownMode.setRule(.allow, for: .assistant)
        XCTAssertEqual(dispatcher.perform(action: "delete_messages", params: params).failureValue, .declined)
        let unrestricted = try XCTUnwrap(environment.confirmations.last)
        XCTAssertNil(unrestricted.oneTime)
        XCTAssertEqual(unrestricted.always?.label, unlocked.always?.label)
        XCTAssertEqual(environment.confirmations.count, 3)
        XCTAssertFalse(environment.calls.contains { $0.hasPrefix("delete") })
    }

    func testLockdownTurnsFullAccessOffAndEveryWriteAsks() {
        var permissions = LocalAgentPermissions(fullAccess: true)
        permissions.lockdown = true
        XCTAssertTrue(permissions.fullAccess, "the stored choice is kept")
        XCTAssertEqual(permissions.rule(for: "read_messages"), .allow)
        for action in ["mute_chat", "send_message", "react", "pin_message", "mark_all_read", "delete_messages"] {
            XCTAssertEqual(permissions.rule(for: action), .confirm, action)
        }
        permissions.actions["mute_chat"] = .allow
        XCTAssertEqual(permissions.rule(for: "mute_chat"), .confirm, "an action the user allowed still asks in Lockdown Mode")
        permissions.lockdown = false
        XCTAssertEqual(permissions.rule(for: "mute_chat"), .allow)
    }

    func testLockdownDeniesUIControlWithAClearReason() {
        let environment = FakeEnvironment()
        var permissions = LocalAgentPermissions()
        permissions.lockdown = true
        let dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { permissions })
        for action in ["ui_press", "ui_action", "ui_set_value"] {
            XCTAssertEqual(permissions.rule(for: action), .deny, action)
            let error = dispatcher.perform(action: action, params: ["id": "s1e1"]).failureValue
            XCTAssertEqual(error, .lockdown(action))
            XCTAssertTrue(error?.text.contains("Lockdown Mode is on") ?? false)
        }
        for action in ["ui_snapshot", "ui_scroll", "ui_focus"] {
            XCTAssertNotEqual(permissions.rule(for: action), .deny, action)
        }
        permissions.lockdown = false
        XCTAssertNotEqual(permissions.rule(for: "ui_press"), .deny)
    }
}
