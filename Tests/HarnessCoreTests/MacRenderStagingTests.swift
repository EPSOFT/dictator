import XCTest
@testable import HarnessCore

final class MacRenderStagingTests: XCTestCase {
    func testScriptApprovalIncludesTheEntireSourceAndRenderOptions() throws {
        let renderer = MacRenderer(journal: Journal(url: nil), blender: { "/usr/bin/false" })
        var question: MacConfirmation?
        renderer.confirm = { question = $0; return false }
        let source = String(repeating: "\n", count: 510) + "pass"
        let options = try MacRenderOptions.parse(ToolArguments(["format": "exr", "camera": "Cam"])).get()
        XCTAssertThrowsError(try renderer.start(name: "test.py", data: Data(source.utf8), options: options).get())
        let approval = try XCTUnwrap(question)
        XCTAssertNil(approval.memoryKey)
        XCTAssertTrue(approval.text.contains(source))
        XCTAssertTrue(approval.text.contains("exr"))
        XCTAssertTrue(approval.text.contains("Cam"))
    }

    private func render(_ command: String) throws -> (MacRenderer, MacRenderer.Job, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("renderer")
        let script = """
        #!/bin/sh
        test "$(wc -c < "$2")" -eq 1048576 || exit 1
        test -f harness_render.py || exit 1
        \(command)
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let jobs = root.appendingPathComponent("jobs")
        let renderer = MacRenderer(journal: Journal(url: nil), folder: jobs, blender: { executable.path })
        let data = Data(repeating: 3, count: 1_048_576)
        let job = try renderer.start(name: "sample.blend", data: data, options: MacRenderOptions()).get()
        let finished = try XCTUnwrap(renderer.wait(job.id, seconds: 5))
        XCTAssertNotNil(finished.finished)
        let log = try XCTUnwrap(finished.log)
        return (renderer, finished, log.deletingLastPathComponent(), log)
    }

    private func checkStagingWasRemoved(at directory: URL) throws {
        let retained = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(retained.contains("sample.blend"), "retained the staged scene")
        XCTAssertFalse(retained.contains("harness_render.py"), "retained the generated driver")
    }

    func testCompletedRenderKeepsOutputAndRetiresInputs() throws {
        let (renderer, job, directory, log) = try render("""
        printf 'fixture output' > render.png
        printf 'HARNESS_DONE\n'
        """)
        let result = try renderer.result(job).get()
        XCTAssertEqual(result["status"] as? String, "done")
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("render.png")), Data("fixture output".utf8))
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "HARNESS_DONE\n")
        try checkStagingWasRemoved(at: directory)
    }

    func testFailedRenderKeepsErrorAndRetiresInputs() throws {
        let (renderer, job, directory, log) = try render("""
        printf 'HARNESS_ERROR: fixture failed\n'
        exit 1
        """)
        guard case let .failure(error) = renderer.result(job) else {
            return XCTFail("expected render failure")
        }
        XCTAssertEqual(error.message, "fixture failed")
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "HARNESS_ERROR: fixture failed\n")
        try checkStagingWasRemoved(at: directory)
    }
}
