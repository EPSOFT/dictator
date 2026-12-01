import Foundation
import XCTest
@testable import HarnessCore

final class LoomDraftClientTests: XCTestCase {
    func testDraftUsesOnlyTheCompletionHookAndRespectsLockdown() throws {
        var hooks = ClientHooks(link: {
            XCTFail("Draft requests must never start an agent turn")
            return nil
        })
        var locked = false
        var completed = 0
        hooks.lockdown = { locked }
        hooks.transform = { system, user, _, _ in
            completed += 1
            XCTAssertTrue(system.contains("Return exactly one JSON object"))
            XCTAssertEqual(user, "Build a panel")
            return .success(#"{"answer":"Ready"}"#)
        }
        let server = ClientServer(socketURL: URL(fileURLWithPath: "/tmp/unused-loom-draft.sock"), hooks: hooks, journal: Journal(url: nil))
        server.peerRefusal = { _, _, _ in nil }
        func request(_ object: [String: String]) throws -> (head: String, body: String) {
            let data = try JSONSerialization.data(withJSONObject: object)
            return exchange("POST /v1/loom/draft HTTP/1.1\r\nContent-Length: \(data.count)\r\n\r\n" + String(decoding: data, as: UTF8.self), serve: server.serve)
        }
        let result = try request(["prompt": "Build a panel"])
        XCTAssertTrue(result.head.contains("200"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.body.utf8)) as? [String: String])
        XCTAssertEqual(body["reply"], #"{"answer":"Ready"}"#)
        XCTAssertTrue(try request([:]).head.contains("400"))
        locked = true
        XCTAssertTrue(try request(["prompt": "Build a panel"]).head.contains("403"))
        XCTAssertEqual(completed, 1)
    }
}
