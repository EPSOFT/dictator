import XCTest
@testable import HarnessCore

final class StorageSizeTests: XCTestCase {
    func testStorageSizeIncludesSparseAndHiddenFilesButNotNestedLinks() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vm = root.appendingPathComponent("vm")
        let cache = root.appendingPathComponent("cache/nested")
        try files.createDirectory(at: vm, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: cache, withIntermediateDirectories: true)
        let hidden = cache.appendingPathComponent(".sample")
        try Data([1, 2, 3]).write(to: hidden)
        let sparse = vm.appendingPathComponent("disk")
        try Data().write(to: sparse)
        let handle = try FileHandle(forWritingTo: sparse)
        let offset: UInt64 = 8 * 1024 * 1024
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        try files.createSymbolicLink(at: vm.appendingPathComponent("disk-link"), withDestinationURL: sparse)
        try files.createSymbolicLink(at: vm.appendingPathComponent("cache-link"), withDestinationURL: cache)
        try Data([4, 5]).write(to: root.appendingPathComponent("ignored"))

        XCTAssertEqual(Harness.storageBytes(root, allocated: false), Int64(offset) + 4)
        XCTAssertEqual(Harness.storageBytes(root, allocated: true), Harness.allocatedSize(sparse) + Harness.allocatedSize(hidden))
    }

    func testStorageSizeFollowsTheRootOfAManagedDirectory() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let destination = root.appendingPathComponent("separate")
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let disk = destination.appendingPathComponent("disk")
        try Data([1, 2, 3, 4]).write(to: disk)
        try files.createSymbolicLink(at: root.appendingPathComponent("vm"), withDestinationURL: destination)

        XCTAssertEqual(Harness.storageBytes(root, allocated: false), 4)
        XCTAssertEqual(Harness.storageBytes(root, allocated: true), Harness.allocatedSize(disk))
    }
}
