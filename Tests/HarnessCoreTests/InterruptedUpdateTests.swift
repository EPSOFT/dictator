import XCTest
@testable import HarnessCore

final class InterruptedUpdateTests: XCTestCase {
    private func withHarness(_ run: (Harness, HarnessPaths) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rollback-probe-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HarnessPaths(root: root)
        try FileManager.default.createDirectory(at: paths.vm, withIntermediateDirectories: true)
        let harness = try Harness(paths: paths, secrets: SecretStore(service: "local.rollback-probe.\(UUID())"))
        harness.handlesSignals = false
        try run(harness, paths)
    }

    func testUnresolvedRecoverySurvivesBackupExpiry() throws {
        try withHarness { harness, paths in
            try Data("before-update".utf8).write(to: paths.diskBeforeUpdate)
            try Data().write(to: paths.updateInProgress)
            try FileManager.default.createDirectory(at: paths.disk, withIntermediateDirectories: false)
            harness.recoverInterruptedUpdate()
            harness.settleUpdateRestorePoint(realTurn: false, now: Date().addingTimeInterval(Harness.restorePointLifetime + 60))
            XCTAssertTrue(FileManager.default.fileExists(atPath: paths.updateInProgress.path), "recovery must remain pending")
            XCTAssertTrue(harness.hasUpdateRestorePoint, "the pending recovery must keep its only backup")
            XCTAssertThrowsError(try harness.removeDiskCopy(paths.diskBeforeUpdate).get())
            XCTAssertNil(harness.diskCopies().first { $0.kind == .beforeUpdate }?.removesAt)
        }
    }

    func testRecoveryRetriesAfterAnInterruptedRollback() throws {
        try withHarness { harness, paths in
            let previous = Data("before-update".utf8)
            try previous.write(to: paths.diskBeforeUpdate)
            try Data("interrupted-update".utf8).write(to: paths.disk)
            try FileManager.default.createDirectory(at: paths.updateInProgress, withIntermediateDirectories: false)

            XCTAssertThrowsError(try harness.restoreUpdateRestorePoint().get())
            XCTAssertEqual(try Data(contentsOf: paths.disk), previous)
            XCTAssertEqual(try Data(contentsOf: paths.diskBeforeUpdate), previous)

            try FileManager.default.removeItem(at: paths.updateInProgress)
            try Data().write(to: paths.updateInProgress)
            try Data("booting:9:kept".utf8).write(to: paths.runningMarker)
            try harness.recoverInterruptedUpdate().get()

            XCTAssertEqual(try Data(contentsOf: paths.disk), previous)
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.runningMarker.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.updateInProgress.path))
            XCTAssertFalse(harness.hasUpdateRestorePoint)
        }
    }

    func testWritingTheRecoveryMarkerMustSucceedBeforeUpdate() throws {
        try withHarness { harness, paths in
            try Data(repeating: 3, count: 8192).write(to: paths.disk)
            let missing = paths.vm.appendingPathComponent("missing-marker-destination")
            try FileManager.default.createSymbolicLink(at: paths.updateInProgress, withDestinationURL: missing)
            XCTAssertThrowsError(try harness.makeUpdateRestorePoint().get())
            XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        }
    }

    func testVolumesWithoutExclusiveRenameCanPublishTheMarkerWithoutOverwritingOne() throws {
        try withHarness { harness, paths in
            let marker = paths.vm.appendingPathComponent("prepared-marker")
            let unsupported: (String, String) -> Int32 = { _, _ in
                errno = ENOTSUP
                return -1
            }
            try Data([1]).write(to: marker)
            XCTAssertEqual(harness.publishUpdateMarker(marker, exclusiveRename: unsupported), 0)
            XCTAssertEqual(try Data(contentsOf: paths.updateInProgress), Data([1]))

            try Data([2]).write(to: marker)
            XCTAssertEqual(harness.publishUpdateMarker(marker, exclusiveRename: unsupported), EEXIST)
            XCTAssertEqual(try Data(contentsOf: paths.updateInProgress), Data([1]))
            XCTAssertEqual(try Data(contentsOf: marker), Data([2]))
        }
    }

    func testLegacyMarkerWithTheRestoredDiskCanFinishRecovery() throws {
        try withHarness { harness, paths in
            let previous = Data("before-update".utf8)
            try previous.write(to: paths.disk)
            try Data().write(to: paths.updateInProgress)

            try harness.recoverInterruptedUpdate().get()

            XCTAssertFalse(FileManager.default.fileExists(atPath: paths.updateInProgress.path))
            XCTAssertEqual(try Data(contentsOf: paths.disk), previous)
        }
    }

    func testMissingBackupForTheCurrentMarkerKeepsRecoveryPending() throws {
        try withHarness { harness, paths in
            let working = Data(repeating: 3, count: 8192)
            try working.write(to: paths.disk)
            try harness.makeUpdateRestorePoint().get()
            try FileManager.default.removeItem(at: paths.diskBeforeUpdate)

            XCTAssertThrowsError(try harness.recoverInterruptedUpdate().get())

            XCTAssertTrue(FileManager.default.fileExists(atPath: paths.updateInProgress.path))
            XCTAssertEqual(try Data(contentsOf: paths.disk), working)
        }
    }

    func testVerifiedRebuildClearsPendingRecoveryAndKeepsAnyBackup() throws {
        for hasBackup in [true, false] {
            try withHarness { harness, paths in
                let clean = Data("verified-clean-disk".utf8)
                let previous = Data("before-update".utf8)
                try Data().write(to: paths.updateInProgress)
                if hasBackup {
                    try previous.write(to: paths.diskBeforeUpdate)
                }
                try clean.write(to: paths.disk)

                try harness.saveProvisionedSnapshot(installed: [], pending: [])
                try harness.recoverInterruptedUpdate().get()

                XCTAssertFalse(FileManager.default.fileExists(atPath: paths.updateInProgress.path))
                XCTAssertFalse(FileManager.default.fileExists(atPath: paths.disk.path))
                XCTAssertEqual(try Data(contentsOf: paths.baseDisk), clean)
                if hasBackup {
                    XCTAssertEqual(try Data(contentsOf: paths.diskBeforeUpdate), previous)
                }
                harness.settleUpdateRestorePoint(realTurn: true)
                XCTAssertFalse(harness.hasUpdateRestorePoint)
            }
        }
    }

    func testStartupReturnsTheRecoveryErrorBeforeBooting() throws {
        try withHarness { harness, paths in
            try Data("before-update".utf8).write(to: paths.diskBeforeUpdate)
            try Data().write(to: paths.updateInProgress)
            try FileManager.default.createDirectory(at: paths.disk, withIntermediateDirectories: false)

            let completed = expectation(description: "startup refused")
            harness.run(fresh: false) { result in
                guard case let .failure(error as HarnessFailure) = result else {
                    XCTFail("startup must fail when recovery fails")
                    completed.fulfill()
                    return
                }
                XCTAssertTrue(error.message.contains("putting the VM disk back failed"), error.message)
                completed.fulfill()
            }
            wait(for: [completed], timeout: 2)
            XCTAssertTrue(harness.hasUpdateRestorePoint)
            XCTAssertTrue(FileManager.default.fileExists(atPath: paths.updateInProgress.path))
        }
    }

    func testFailedRollbackMustRemainPendingAfterUpdateEnds() throws {
        try withHarness { harness, paths in
            try Data(repeating: 3, count: 8192).write(to: paths.disk)
            XCTAssertTrue(harness.beginUpdate())
            try harness.makeUpdateRestorePoint().get()
            try FileManager.default.removeItem(at: paths.disk)
            try FileManager.default.createDirectory(at: paths.disk, withIntermediateDirectories: false)
            XCTAssertThrowsError(try harness.restoreUpdateRestorePoint().get())
            harness.endUpdate()
            XCTAssertTrue(FileManager.default.fileExists(atPath: paths.updateInProgress.path), "next startup must be able to retry")
            XCTAssertTrue(harness.hasUpdateRestorePoint)
        }
    }
}
