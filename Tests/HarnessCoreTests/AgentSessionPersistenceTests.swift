import XCTest
@testable import HarnessCore

final class AgentSessionPersistenceTests: XCTestCase {
    func testConcurrentSessionWritesAndRemovalsSurviveReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sessions.json")
        let sessions = AgentSessions(url: url, generation: "fixture")
        let count = 64
        for index in 0..<count {
            sessions.set("old", for: "old-\(index)")
        }

        DispatchQueue.concurrentPerform(iterations: count) { index in
            sessions.set("session-\(index)", for: "chat-\(index)")
            sessions.register(id: "run-\(index)", for: "chat-\(index)")
            _ = sessions.remove { $0 == "old-\(index)" }
        }

        let reopened = AgentSessions(url: url, generation: "fixture")
        XCTAssertFalse(reopened.wasReset)
        XCTAssertEqual((0..<count).compactMap { reopened.session(for: "chat-\($0)") }.count, count)
        XCTAssertEqual((0..<count).compactMap { reopened.key(forId: "run-\($0)") }.count, count)
        XCTAssertEqual((0..<count).compactMap { reopened.session(for: "old-\($0)") }.count, 0)
    }

    func testReopeningThenChangingGenerationClearsSavedSessionMappings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("sessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("sessions.json")
        let first = AgentSessions(url: url, generation: "one")
        first.set("session", for: "chat")
        first.register(id: "run", for: "chat")

        let reopened = AgentSessions(url: url, generation: "one")
        XCTAssertEqual(reopened.session(for: "chat"), "session")
        XCTAssertEqual(reopened.key(forId: "run"), "chat")

        XCTAssertTrue(AgentSessions(url: url, generation: "two").wasReset)
        let reset = AgentSessions(url: url, generation: "two")
        XCTAssertFalse(reset.wasReset)
        XCTAssertNil(reset.session(for: "chat"))
        XCTAssertNil(reset.key(forId: "run"))
    }

}
