import XCTest
@testable import HarnessCore

final class IntegrityManifestTests: XCTestCase {
    func testManifestChangesKeepPathOrderAndExistingComparisonRules() {
        let old = IntegrityWatch.Entry(kind: "file", mode: 420, hash: "first", size: 12, stored: true)
        let edited = IntegrityWatch.Entry(kind: "file", mode: 420, hash: "second", size: 18, stored: true)
        let metadataOnly = IntegrityWatch.Entry(kind: "file", mode: 420, hash: "first", size: 12, stored: false)
        let before = ["sample/z-edited": old, "sample/b-removed": old, "sample/c-stored": old]
        let after = ["sample/a-added": edited, "sample/c-stored": metadataOnly, "sample/z-edited": edited]
        let changes = IntegrityWatch.changes(from: before, to: after)

        XCTAssertEqual(changes, [
            IntegrityWatch.Change(path: "sample/a-added", before: nil, after: edited),
            IntegrityWatch.Change(path: "sample/b-removed", before: old, after: nil),
            IntegrityWatch.Change(path: "sample/z-edited", before: old, after: edited)
        ])
        XCTAssertTrue(IntegrityWatch.changes(from: before, to: before).isEmpty)
    }
}
