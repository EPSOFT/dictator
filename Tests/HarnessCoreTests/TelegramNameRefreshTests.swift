import XCTest
@testable import HarnessCore

final class TelegramNameRefreshTests: XCTestCase {
    func testDecliningChatNamesStopsContactLookupForThatAccount() {
        let lock = NSLock()
        var calls: [String] = []
        let names = TelegramChatNames(journal: nil) { action, _, account in
            lock.withLock { calls.append("\(account)/\(action)") }
            if account == "declined" && action == "list_chats" {
                return .failure("The user declined this request.")
            }
            return .success(Data())
        }

        _ = names.names(account: "declined")
        _ = names.names(account: "declined")
        _ = names.names(account: "allowed")
        XCTAssertEqual(lock.withLock { calls }, ["declined/list_chats", "allowed/list_chats", "allowed/list_contacts"])
    }

    func testContactDeclineAfterChatListFailureStillPausesRefresh() {
        let lock = NSLock()
        var calls: [String] = []
        let names = TelegramChatNames(journal: nil) { action, _, _ in
            lock.withLock { calls.append(action) }
            return .failure(action == "list_chats" ? "Temporarily unavailable" : "The user declined this request.")
        }

        _ = names.names(account: "fixture")
        _ = names.names(account: "fixture")
        XCTAssertEqual(lock.withLock { calls }, ["list_chats", "list_contacts"])
    }
}
