import Foundation
import XCTest
@testable import HarnessCore

final class EnterableDirectoryTests: XCTestCase {
    func testScratchDirectoriesStayEnterableUnderANarrowUmask() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("enterable-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let previous = umask(0o177)
        defer { umask(previous) }
        for name in ["extract", "seed"] {
            let directory = root.appendingPathComponent("cache", isDirectory: true).appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createEnterableDirectory(at: directory)
            let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber).intValue
            XCTAssertEqual(mode & 0o700, 0o700, name)
            XCTAssertEqual(mode & 0o077, 0, name)
            try Data("x".utf8).write(to: directory.appendingPathComponent("user-data"))
        }
    }
}
