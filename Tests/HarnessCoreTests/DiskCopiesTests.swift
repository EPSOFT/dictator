import XCTest
@testable import HarnessCore

final class DiskCopiesTests: XCTestCase {
    private func harness() throws -> (Harness, HarnessPaths) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("disk-copies-\(UUID().uuidString)/AgentHarness", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: SecretStore(service: "org.telegram.agent-harness.tests.disk-copies.\(getpid())"))
        harness.handlesSignals = false
        try FileManager.default.createDirectory(at: paths.vm, withIntermediateDirectories: true)
        return (harness, paths)
    }

    func testCopiesBesideTheAgentsDisksAreListedWithTheirKindAndRemovalDate() throws {
        let (harness, paths) = try harness()
        try Data(repeating: 1, count: 4096).write(to: paths.baseDisk)
        try Data(repeating: 2, count: 4096).write(to: paths.disk)
        XCTAssertEqual(harness.diskCopies(), [], "the clean snapshot and the disk in use are not copies")
        try Harness.keepAsResetCopy(paths)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.disk.path))
        try Data(repeating: 3, count: 4096).write(to: paths.disk)
        XCTAssertNoThrow(try harness.makeUpdateRestorePoint().get())
        try Data(repeating: 4, count: 4096).write(to: paths.vm.appendingPathComponent("disk-after-cascade.raw"))
        try Data(repeating: 5, count: 16).write(to: paths.vm.appendingPathComponent("console.log"))
        let copies = harness.diskCopies()
        XCTAssertEqual(copies.map(\.url.lastPathComponent), ["disk-after-cascade.raw", "disk-before-reset.raw", "disk-before-update.raw"])
        XCTAssertEqual(copies.map(\.kind), [.other, .beforeReset, .beforeUpdate])
        XCTAssertEqual(copies.map(\.canPutBack), [false, true, false])
        let reset = try XCTUnwrap(copies.first { $0.kind == .beforeReset })
        XCTAssertLessThan(abs(reset.kept.timeIntervalSinceNow), 60, "a copy counts from when it was kept, not when the disk was first made")
        XCTAssertEqual(reset.removesAt?.timeIntervalSince(reset.kept) ?? 0, Harness.resetCopyLifetime, accuracy: 1)
        XCTAssertNil(copies.first { $0.kind == .other }?.removesAt, "a file Dictator didn't make is never removed on its own")
        XCTAssertGreaterThan(reset.allocatedBytes, 0)
    }

    func testADiskFromBeforeAResetIsRemovedAfterAWeek() throws {
        let (harness, paths) = try harness()
        try Data(repeating: 2, count: 4096).write(to: paths.disk)
        try Harness.keepAsResetCopy(paths)
        try Data(repeating: 4, count: 4096).write(to: paths.vm.appendingPathComponent("manual.raw"))
        harness.settleDiskCopies(now: Date().addingTimeInterval(Harness.resetCopyLifetime - 3600))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.diskBackup.path), "kept for a week")
        harness.settleDiskCopies(now: Date().addingTimeInterval(Harness.resetCopyLifetime + 60))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.diskBackup.path))
        XCTAssertEqual(harness.diskCopies().map(\.url.lastPathComponent), ["manual.raw"])
    }

    func testAResetKeepsTheDisksFromEarlierResets() throws {
        let (harness, paths) = try harness()
        let slots = Harness.resetCopySlots(paths)
        let now = Date()
        func disk(_ byte: UInt8) -> Data {
            return Data(repeating: byte, count: 4096)
        }
        XCTAssertEqual(slots.count, Harness.resetCopyLimit)
        XCTAssertEqual(slots.first, paths.diskBackup)
        for (index, slot) in slots.enumerated() {
            try disk(UInt8(index + 1)).write(to: paths.disk)
            XCTAssertEqual(try Harness.keepAsResetCopy(paths, now: now.addingTimeInterval(TimeInterval(index) * 3600)), slot)
        }
        XCTAssertEqual(try slots.map { try Data(contentsOf: $0) }, [disk(1), disk(2), disk(3)], "a second reset doesn't replace the disk the first one kept")
        XCTAssertEqual(harness.diskCopies().map(\.kind), [.beforeReset, .beforeReset, .beforeReset])
        XCTAssertEqual(harness.diskCopies().map(\.canPutBack), [true, true, true])

        try disk(4).write(to: paths.disk)
        XCTAssertEqual(try Harness.keepAsResetCopy(paths, now: now.addingTimeInterval(3 * 3600)), slots[2], "when every copy is in use, the newest one gives way")
        XCTAssertEqual(try slots.map { try Data(contentsOf: $0) }, [disk(1), disk(2), disk(4)], "the earlier disks stay for their full week")

        harness.settleDiskCopies(now: now.addingTimeInterval(Harness.resetCopyLifetime + 1800))
        XCTAssertEqual(Set(harness.diskCopies().map(\.url.lastPathComponent)), Set(slots.dropFirst().map(\.lastPathComponent)), "each copy leaves a week after it was kept")
        try disk(5).write(to: paths.disk)
        XCTAssertEqual(try Harness.keepAsResetCopy(paths), slots[0], "a freed name is used again")

        try disk(6).write(to: paths.disk)
        XCTAssertNoThrow(try harness.putBackDiskCopy(slots[1]).get())
        XCTAssertEqual(try Data(contentsOf: paths.disk), disk(2), "an earlier disk goes back like the latest one")
        XCTAssertEqual(try Data(contentsOf: slots[1]), disk(6))
    }

    func testRemovingACopyLeavesTheAgentsDiskAlone() throws {
        let (harness, paths) = try harness()
        try Data(repeating: 2, count: 4096).write(to: paths.disk)
        try Harness.keepAsResetCopy(paths)
        try Data(repeating: 3, count: 4096).write(to: paths.disk)
        XCTAssertGreaterThan(try harness.removeDiskCopy(paths.diskBackup).get(), 0)
        XCTAssertEqual(try Data(contentsOf: paths.disk), Data(repeating: 3, count: 4096))
        XCTAssertThrowsError(try harness.removeDiskCopy(paths.diskBackup).get(), "already gone")
        XCTAssertThrowsError(try harness.removeDiskCopy(paths.disk).get(), "the disk in use is not a copy")
        XCTAssertThrowsError(try harness.removeDiskCopy(paths.baseDisk).get())
        XCTAssertThrowsError(try harness.removeDiskCopy(paths.root.appendingPathComponent("config.json")).get())
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.disk.path))
    }

    func testPuttingADiskBackSwapsItWithTheOneInUse() throws {
        let (harness, paths) = try harness()
        try Data(repeating: 2, count: 4096).write(to: paths.disk)
        try Harness.keepAsResetCopy(paths)
        try Data(repeating: 3, count: 4096).write(to: paths.disk)
        try Data("booting 2 kept".utf8).write(to: paths.runningMarker)
        XCTAssertNoThrow(try harness.putBackDiskCopy(paths.diskBackup).get())
        XCTAssertEqual(try Data(contentsOf: paths.disk), Data(repeating: 2, count: 4096), "the old disk is the agent's again")
        XCTAssertEqual(try Data(contentsOf: paths.diskBackup), Data(repeating: 3, count: 4096), "the disk it replaced is kept, so the user can switch back")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.runningMarker.path), "the next start doesn't count the failed boots of the other disk")
        let swapped = try XCTUnwrap(harness.diskCopies().first)
        XCTAssertLessThan(abs(swapped.kept.timeIntervalSinceNow), 60)

        try FileManager.default.removeItem(at: paths.disk)
        XCTAssertNoThrow(try harness.putBackDiskCopy(paths.diskBackup).get())
        XCTAssertEqual(try Data(contentsOf: paths.disk), Data(repeating: 3, count: 4096))
        XCTAssertEqual(harness.diskCopies(), [])

        try Data(repeating: 9, count: 4096).write(to: paths.diskBeforeUpdate)
        XCTAssertThrowsError(try harness.putBackDiskCopy(paths.diskBeforeUpdate).get(), "the update restore point goes back through Updates")
        XCTAssertEqual(try Data(contentsOf: paths.disk), Data(repeating: 3, count: 4096))
    }
}
