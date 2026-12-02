import XCTest
@testable import HarnessCore

final class UsageSnapshotTests: XCTestCase {
    func testStatusUsesTheRunningCountWhenItsFileIsUnavailable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = HarnessPaths(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = try Harness(paths: paths, secrets: SecretStore(service: "fixture-\(UUID().uuidString)"))
        let saved = UsageCounter(url: paths.usage, limit: 10)
        _ = saved.consume()
        _ = saved.consume()
        XCTAssertEqual(harness.requestsToday, 2)

        let proxy = ProxyServer(config: .default, llmKey: nil, agentAPIKey: "", journal: Journal(url: nil), usageURL: paths.usage)
        harness.stateLock.withLock { harness.currentProxy = proxy }
        XCTAssertEqual(harness.requestsToday, 2)
        try FileManager.default.removeItem(at: paths.usage)
        XCTAssertEqual(harness.requestsToday, 2)
        XCTAssertEqual(harness.controlStatus()["requests_today"] as? Int, 2)

        harness.stateLock.withLock { harness.currentProxy = nil }
        XCTAssertEqual(harness.requestsToday, 0)
    }

    func testReadingAnotherDayDoesNotResetTheRunningCounter() throws {
        let now = Date()
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        let counter = UsageCounter(url: nil, limit: 10, now: now)
        _ = counter.consume(now: now)
        XCTAssertEqual(counter.usedToday(now: tomorrow), 0)
        XCTAssertEqual(counter.usedToday(now: now), 1)
        XCTAssertEqual(counter.consume(now: tomorrow).count, 1)
        XCTAssertEqual(counter.usedToday(now: tomorrow), 1)
    }
}
