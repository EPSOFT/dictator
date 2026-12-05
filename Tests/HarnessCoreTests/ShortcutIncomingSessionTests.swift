import XCTest
@testable import HarnessCore

final class ShortcutIncomingSessionTests: XCTestCase {
    func testConversationsStartedByOthersCannotChangeOrRunShortcuts() {
        for tool in ["save_shortcut", "pin_shortcut", "delete_shortcut", "run_shortcut"] {
            XCTAssertTrue(LockdownPolicy.shortcutChanges.contains(tool), tool)
            XCTAssertFalse(InjectionGuard.othersMayUse(service: "telegram", tool: tool), "\(tool) is off in conversations others started")
            XCTAssertFalse(LockdownPolicy.allows(service: "telegram", tool: tool, telegramRule: { _ in "allow" }), "\(tool) is off in Lockdown Mode")
        }
        XCTAssertTrue(InjectionGuard.othersMayUse(service: "telegram", tool: "list_shortcuts"))
    }

    func testShortcutWritesNeedTheUsersAnswerAfterOutsideContent() {
        for tool in ["save_shortcut", "pin_shortcut", "run_shortcut"] {
            XCTAssertTrue(InjectionGuard.persistingTools["telegram"]?.contains(tool) == true, tool)
        }
    }
}
