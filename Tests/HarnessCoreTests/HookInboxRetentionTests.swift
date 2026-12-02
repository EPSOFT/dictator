import Foundation
import XCTest
@testable import HarnessCore

final class HookInboxRetentionTests: XCTestCase {
    func testAddingOneDeliveryAtCapacityKeepsOtherReceiptsAfterReopening() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("inbox.json")
        let current = Date(timeIntervalSince1970: 1_700_000_000)
        let seen = Dictionary(uniqueKeysWithValues: (1...AppHooks.maximumSeen).map {
            ("sample-\($0)", current.addingTimeInterval(-Double($0)))
        })
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(AppHookInbox(seen: seen)).write(to: url)
        let hooks = AppHooks(url: nil, inboxURL: url, journal: Journal(url: nil), now: { current })
        hooks.coalesce = 60
        _ = try hooks.create(event: AppHook.Event.messageReceived.rawValue, instructions: "Summarize sample events", title: nil, agent: nil, chats: ["101"], reportTo: "101").get()
        let result = hooks.receive(.messageReceived, chat: "101", kind: "group", title: "Sample", messages: [["text": "Test message"]], delivery: "latest")
        XCTAssertEqual(result.matched, 1)
        XCTAssertFalse(result.duplicate)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let saved = try decoder.decode(AppHookInbox.self, from: Data(contentsOf: url))
        XCTAssertEqual(saved.seen.count, AppHooks.maximumSeen)
        XCTAssertEqual(saved.seen["latest"], current)
        XCTAssertNil(saved.seen["sample-\(AppHooks.maximumSeen)"])
        XCTAssertEqual(saved.seen["sample-\(AppHooks.maximumSeen - 1)"], seen["sample-\(AppHooks.maximumSeen - 1)"])
        XCTAssertEqual(saved.batches.count, 1)
        let reopened = AppHooks(url: nil, inboxURL: url, journal: Journal(url: nil), now: { current })
        XCTAssertTrue(reopened.receive(.messageReceived, chat: "101", kind: "group", title: "Sample", messages: [["text": "Test message"]], delivery: "latest").duplicate)
    }
}
