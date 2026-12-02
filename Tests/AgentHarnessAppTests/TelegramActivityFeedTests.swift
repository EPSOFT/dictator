import Foundation
import HarnessCore
import XCTest
@testable import AgentHarnessApp

@MainActor
final class TelegramActivityFeedTests: XCTestCase {
    func testClearingDiscardsAnInFlightSnapshotAndLoadsNewActivity() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("activity-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let oldRecord = #"{"action":"old","date":"2026-01-01T00:00:00Z","outcome":"done"}"#
        let newRecord = #"{"action":"new","date":"2026-01-01T00:00:01Z","outcome":"done"}"#
        try Data(oldRecord.utf8).write(to: url)

        let oldReadStarted = expectation(description: "captured old activity")
        let newReadStarted = expectation(description: "started reread after clearing")
        let releaseOldRead = DispatchSemaphore(value: 0)
        let releaseNewRead = DispatchSemaphore(value: 0)
        defer {
            releaseOldRead.signal()
            releaseNewRead.signal()
        }
        let feed = TelegramActivityFeed(urls: [url]) { urls in
            let snapshot = TelegramActivityLog.read(urls)
            if snapshot.entries.first?.action == "old" {
                oldReadStarted.fulfill()
                _ = releaseOldRead.wait(timeout: .now() + 5)
            } else {
                newReadStarted.fulfill()
                _ = releaseNewRead.wait(timeout: .now() + 5)
            }
            return snapshot
        }

        feed.reload()
        await fulfillment(of: [oldReadStarted], timeout: 5)
        feed.clear()
        XCTAssertEqual(try Data(contentsOf: url), Data())
        try Data(newRecord.utf8).write(to: url)
        releaseOldRead.signal()

        await fulfillment(of: [newReadStarted], timeout: 5)
        XCTAssertEqual(feed.snapshot, .empty, "the older read must not republish cleared activity")
        releaseNewRead.signal()

        for _ in 0..<200 where feed.snapshot.entries.first?.action != "new" {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(feed.snapshot.entries.map(\.action), ["new"])
    }
}
