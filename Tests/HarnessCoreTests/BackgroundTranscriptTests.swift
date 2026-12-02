import Foundation
import XCTest
@testable import HarnessCore

final class BackgroundTranscriptTests: XCTestCase {
    func testProgressKeepsPreviouslyReturnedSnapshotsAndPersistsTheLatestTranscript() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("tasks.json")
        let tasks = BackgroundTasks(url: url, journal: Journal(url: nil), link: { nil }, isAppConnected: { true }, deliver: { _ in true })
        let task = tasks.track(title: "Build sample", prompt: "Assemble the fixture", chat: "fixture", source: "", session: "fixture", stop: {})
        XCTAssertNil(task.transcript)

        tasks.noteTracked(task.id, step: ["type": "tool", "id": "sample", "tool": "preview", "status": "running", "label": "Compile"])
        let snapshot = try XCTUnwrap(tasks.task(id: task.id)?.transcript)
        tasks.noteTracked(task.id, step: ["type": "tool_io", "id": "sample", "output": "Completed sample"])
        tasks.noteTracked(task.id, step: ["type": "tool", "id": "sample", "status": "completed"])
        let latest = try XCTUnwrap(tasks.task(id: task.id)?.transcript)
        XCTAssertEqual(latest.count, 1)
        XCTAssertEqual(latest.first?.output, "Completed sample")
        XCTAssertNotNil(latest.first?.ended)
        XCTAssertNil(snapshot.first?.output)
        XCTAssertNil(snapshot.first?.ended)

        tasks.finishTracked(task.id, result: "Done", failed: false)
        tasks.noteTracked(task.id, step: ["type": "status", "text": "Late update"])
        let reloaded = BackgroundTasks(url: url, journal: Journal(url: nil), link: { nil }, isAppConnected: { true }, deliver: { _ in true })
        XCTAssertEqual(reloaded.task(id: task.id)?.transcript, latest)
        XCTAssertEqual(reloaded.task(id: task.id)?.status, .finished)
    }
}
