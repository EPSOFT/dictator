import XCTest
@testable import LocalAgent

final class LocalAgentProtectedScreenTextTests: LocalAgentTestCase {
    private var environment: EngineEnvironment!
    private var dispatcher: LocalAgentActionDispatcher!
    private let secret = "CANARY-2FA-PW"

    override func setUp() {
        environment = EngineEnvironment()
        dispatcher = LocalAgentActionDispatcher(environment: environment, permissions: { LocalAgentPermissions(fullAccess: false) })
    }

    private func currentScreen(kind: String, title: String?, contextNames: [String]) throws -> [String: Any] {
        environment.screen = LocalAgentScreen(kind: kind, title: title, visibleText: [secret, "Please create a password"], contextNames: contextNames)
        return try XCTUnwrap(dispatcher.perform(action: "current_screen", params: [:]).get() as? [String: Any])
    }

    func testTwoStepVerificationScreenReturnsNoVisibleText() throws {
        let result = try currentScreen(kind: "loom_screen", title: "Your Password", contextNames: ["InputDataUI.LoomScreenController", "settings_twostep"])
        XCTAssertNil(result["visible_text"])
        XCTAssertEqual(result["protected"] as? Bool, true)
        XCTAssertEqual(result["title"] as? String, "Your Password")
        XCTAssertFalse(String(describing: result).contains(secret))
    }

    func testEveryProtectedScreenKindReturnsNoVisibleText() throws {
        let names = ["settings_passcode", "auth_password", "payments_card", "wallet_authorize", "settings_sessions", "passport_create_password", "InputDataUI.TwoStepVerificationController", "PasscodeUI.PasscodeController", "AIAssistantUI.AIAssistantProtectedScreen"]
        for name in names {
            let result = try currentScreen(kind: "loom_screen", title: nil, contextNames: [name])
            XCTAssertNil(result["visible_text"], name)
            XCTAssertEqual(result["protected"] as? Bool, true, name)
        }
    }

    func testOrdinaryScreensKeepVisibleText() throws {
        for names in [[], ["InputDataUI.LoomScreenController", "settings_appearance"], ["ChatUI.ChatController"]] {
            let result = try currentScreen(kind: "loom_screen", title: "Appearance", contextNames: names)
            XCTAssertEqual(result["visible_text"] as? [String], [secret, "Please create a password"])
            XCTAssertNil(result["protected"])
        }
    }
}
