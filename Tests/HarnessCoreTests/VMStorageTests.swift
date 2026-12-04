import XCTest
@testable import HarnessCore

final class VMStorageTests: XCTestCase {
    private var root: URL!
    private var elsewhere: URL!
    private var secrets: SecretStore!

    override func setUpWithError() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("vm-storage-\(UUID().uuidString)")
        root = base.appendingPathComponent("AgentHarness", isDirectory: true)
        elsewhere = base.appendingPathComponent("Drive", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        secrets = SecretStore(service: "org.telegram.agent-harness.tests.storage.\(getpid())")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    func testMissingDriveRecognitionSurvivesLocalization() {
        for language in CoreL10n.languages {
            let message = VMStorage.missingMessage(volume: "Drive", language: language)
            XCTAssertTrue(VMStorage.isMissingMessage(message), language)
        }
        XCTAssertFalse(VMStorage.isMissingMessage("Another storage problem"))
    }

    func testPickedFoldersGetOneTeleharnessFolder() {
        XCTAssertEqual(VMStorage.storageRoot(forPicked: URL(fileURLWithPath: "/Volumes/T7")).path, "/Volumes/T7/Dictator VM")
        XCTAssertEqual(VMStorage.storageRoot(forPicked: URL(fileURLWithPath: "/Volumes/T7/Dictator VM")).path, "/Volumes/T7/Dictator VM")
        XCTAssertEqual(VMStorage.storageRoot(forPicked: URL(fileURLWithPath: "/Volumes/T7/Teleharness VM")).path, "/Volumes/T7/Teleharness VM")
        let drive = URL(fileURLWithPath: "/Volumes/T7")
        XCTAssertEqual(VMStorage.storageRoot(forPicked: drive, exists: { $0.lastPathComponent == "Teleharness VM" }).path, "/Volumes/T7/Teleharness VM", "picking the drive again finds the VM that is already there under its former name")
        XCTAssertEqual(VMStorage.storageRoot(forPicked: drive, exists: { _ in true }).path, "/Volumes/T7/Dictator VM")
        XCTAssertEqual(VMStorage.storageRoot(forPicked: drive, exists: { _ in false }).path, "/Volumes/T7/Dictator VM")
        XCTAssertEqual(VMStorage.volumeName(of: URL(fileURLWithPath: "/Volumes/T7/Dictator VM")), "T7")
        XCTAssertNil(VMStorage.volumeRoot(of: URL(fileURLWithPath: "/Users/me/VMs")))
        XCTAssertTrue(VMStorage.matches(volume: URL(fileURLWithPath: "/Volumes/T7"), location: URL(fileURLWithPath: "/Volumes/T7/Dictator VM")))
        XCTAssertFalse(VMStorage.matches(volume: URL(fileURLWithPath: "/Volumes/T"), location: URL(fileURLWithPath: "/Volumes/T7/Dictator VM")))
    }

    func testLocationsAreCheckedForRoomPermissionAndPlace() {
        let home = URL(fileURLWithPath: "/Users/me/Library/Application Support/AgentHarness")
        let drive = URL(fileURLWithPath: "/Volumes/T7/Dictator VM")
        let gb: Int64 = 1 << 30
        func check(_ target: URL, current: URL, writable: Bool = true, free: Int64 = 100 << 30) -> VMStorage.Check {
            let volume = VMStorage.Volume(format: "apfs", sparse: true, maximumFileSize: .max, caseSensitive: false, writable: writable, freeBytes: free)
            return VMStorage.check(target: target, defaultRoot: home, current: current, volume: volume, neededBytes: 10 * gb, largestFile: 16 * gb)
        }
        XCTAssertEqual(check(drive, current: home), VMStorage.Check(problem: nil, warnings: []))
        XCTAssertEqual(check(drive, current: home, free: 10 * gb + 100).problem, .notEnoughSpace(needed: 11 * gb, free: 10 * gb + 100))
        XCTAssertEqual(check(drive, current: home, writable: false).problem, .notWritable)
        XCTAssertEqual(check(home.appendingPathComponent("vm/Dictator VM"), current: home).problem, .insideDefault)
        XCTAssertEqual(check(drive, current: drive).problem, .sameLocation)
        XCTAssertEqual(check(drive.appendingPathComponent("vm/Dictator VM"), current: drive).problem, .nestedLocation)
        XCTAssertEqual(check(drive.deletingLastPathComponent(), current: drive).problem, .nestedLocation)
        XCTAssertNil(check(home, current: drive).problem)
    }

    func testFileLimitsAreCheckedBeforeMovingOrProvisioningAnEmptyVM() throws {
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: secrets)
        try HarnessConfig.default.save(to: paths.config)
        let fat = VMStorage.Volume(format: "msdos", sparse: false, maximumFileSize: Int64(UInt32.max), caseSensitive: false, writable: true, freeBytes: 100 << 30)
        harness.storageVolume = { _ in fat }
        let (target, check) = harness.checkStorageMove(to: elsewhere)
        XCTAssertEqual(check.problem, .fileTooLarge(fat.name, 16 << 30, Int64(UInt32.max)))
        XCTAssertThrowsError(try harness.moveStorage(to: elsewhere) { _ in XCTFail("copy started") }.get())
        XCTAssertEqual(try harness.loadConfig().vmLocation, "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        paths.useStorage(elsewhere)
        var result: Result<Void, Error>?
        harness.provision(force: false) { result = $0 }
        XCTAssertThrowsError(try XCTUnwrap(result).get())
        XCTAssertNil(harness.setupProgress)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.vm.path))
        for language in CoreL10n.languages {
            let message = VMStorage.message(try XCTUnwrap(check.problem), language: language)
            XCTAssertTrue(message.contains("FAT"), language)
            XCTAssertTrue(message.contains("APFS"), language)
            XCTAssertFalse(message.contains("%"), language)
        }
        let unknown = VMStorage.Volume(format: "custom", sparse: false, maximumFileSize: nil, caseSensitive: false, writable: true, freeBytes: 100 << 30)
        XCTAssertEqual(unknown.setupProblem(diskBytes: 16 << 30), .unsupportedFormat("CUSTOM"))
        XCTAssertEqual(fat.problem(largestFile: Int64(UInt32.max), requiredFree: 0), nil)
        XCTAssertEqual(fat.problem(largestFile: Int64(UInt32.max) + 1, requiredFree: 0), .fileTooLarge(fat.name, 1 << 32, Int64(UInt32.max)))
    }

    func testNonSparseVolumeBudgetsLogicalBytesForMoveAndBothSetupDisks() throws {
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: secrets)
        try Data().write(to: paths.disk)
        let handle = try FileHandle(forWritingTo: paths.disk)
        let disk: Int64 = 16 << 30
        try handle.truncate(atOffset: UInt64(disk))
        try handle.close()
        func volume(_ sparse: Bool, free: Int64) -> VMStorage.Volume {
            VMStorage.Volume(format: sparse ? "apfs" : "exfat", sparse: sparse, maximumFileSize: .max, caseSensitive: false, writable: true, freeBytes: free)
        }
        harness.storageVolume = { _ in volume(true, free: 2 << 30) }
        XCTAssertNil(harness.checkStorageMove(to: elsewhere).check.problem)
        harness.storageVolume = { _ in volume(false, free: 2 << 30) }
        XCTAssertEqual(harness.checkStorageMove(to: elsewhere).check.problem, .notEnoughSpace(needed: disk + VMStorage.spareBytes, free: 2 << 30, fullSizeFormat: "exFAT"))
        let roomy = volume(false, free: 40 << 30)
        harness.storageVolume = { _ in roomy }
        XCTAssertEqual(harness.checkStorageMove(to: elsewhere).check, VMStorage.Check(problem: nil, warnings: [.noSparseFiles("exFAT")]))
        XCTAssertEqual(volume(false, free: disk).setupProblem(diskBytes: disk), .notEnoughSpace(needed: 2 * disk + VMStorage.spareBytes, free: disk, fullSizeFormat: "exFAT"))
        XCTAssertNil(roomy.setupProblem(diskBytes: disk))
        _ = try harness.removeVM().get()
        harness.storageVolume = { _ in volume(false, free: disk) }
        XCTAssertEqual(harness.checkStorageMove(to: elsewhere).check.problem, volume(false, free: disk).setupProblem(diskBytes: disk))
        XCTAssertEqual(VMStorage.caseConflict(in: ["vm/Cache/first", "vm/cache/second"]), .caseConflict("vm/Cache", "vm/cache"))
    }

    func testVerificationFailureRollsBackAndReportsTheLogicalSizes() throws {
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: secrets)
        let original = Data("original disk".utf8)
        try original.write(to: paths.disk)
        let target = VMStorage.storageRoot(forPicked: elsewhere)
        let dest = target.appendingPathComponent("vm/disk.raw")
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let previous = Data("existing destination disk".utf8)
        try previous.write(to: dest)
        let result = harness.moveStorage(to: elsewhere) { progress in
            if progress == 1 { try? Data([0]).write(to: dest) }
        }
        let format = try XCTUnwrap(VMStorage.Volume.inspect(elsewhere).name)
        XCTAssertThrowsError(try result.get()) { error in
            let detail = HarnessMessage.diagnostic(error)
            XCTAssertTrue(detail.contains("disk.raw"))
            XCTAssertTrue(detail.contains("expected 13"))
            XCTAssertTrue(detail.contains("was 1"))
            XCTAssertTrue(detail.contains(format))
        }
        XCTAssertEqual(try Data(contentsOf: paths.disk), original)
        XCTAssertEqual(try harness.loadConfig().vmLocation, "")
        XCTAssertEqual(try Data(contentsOf: dest), previous)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["vm"])
    }

    func testMoveToMountedDiskImage() throws {
        guard let mount = ProcessInfo.processInfo.environment["DICTATOR_TEST_VM_MOUNT"] else {
            throw XCTSkip("Run scripts/reproduce-vm-storage.py")
        }
        let folder = URL(fileURLWithPath: mount).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: secrets)
        try Data("VM disk".utf8).write(to: paths.disk)
        let file = try FileHandle(forWritingTo: paths.disk)
        try file.truncate(atOffset: 16 << 30)
        try file.close()
        let volume = VMStorage.Volume.inspect(folder)
        if volume.format == "msdos" {
            XCTAssertThrowsError(try harness.moveStorage(to: folder) { _ in XCTFail("copy started") }.get())
            XCTAssertEqual(try GoldenImage.size(paths.disk), 16 << 30)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
            paths.useStorage(folder)
            var setup: Result<Void, Error>?
            harness.provision(force: false) { setup = $0 }
            XCTAssertThrowsError(try XCTUnwrap(setup).get())
            XCTAssertNil(harness.setupProgress)
        } else {
            _ = try harness.moveStorage(to: folder) { _ in }.get()
            XCTAssertEqual(try GoldenImage.size(paths.disk), 16 << 30)
            XCTAssertEqual(Harness.allocatedSize(paths.disk) < 16 << 30, volume.sparse)
            XCTAssertEqual(try harness.loadConfig().vmLocation, paths.storageRoot.path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("vm/disk.raw").path))
        }
    }

    func testAnUnpluggedDriveIsMissingButThisMacNeverIs() {
        let drive = URL(fileURLWithPath: "/Volumes/T7/Dictator VM")
        XCTAssertEqual(VMStorage.availability(location: nil) { _ in false }, .local)
        XCTAssertEqual(VMStorage.availability(location: drive) { _ in true }, .available(volume: "T7"))
        XCTAssertEqual(VMStorage.availability(location: drive) { $0 != "/Volumes/T7" }, .missing(volume: "T7"))
        XCTAssertEqual(VMStorage.availability(location: drive) { $0 == "/Volumes/T7" }, .missing(volume: "T7"))
        XCTAssertTrue(VMStorage.missingMessage(volume: "T7").contains("(T7) isn't connected"))
    }

    func testPreparingExistingVMStorageTightensOnlyItsDataDirectories() throws {
        let paths = HarnessPaths(root: root)
        paths.useStorage(elsewhere)
        let manager = FileManager.default
        try XCTSkipUnless(try elsewhere.resourceValues(forKeys: [.volumeSupportsAccessPermissionsKey]).volumeSupportsAccessPermissions == true)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: elsewhere.path)
        for directory in [paths.vm, paths.cache] {
            try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        }
        try Data("disk".utf8).write(to: paths.disk)

        try paths.prepare()

        for directory in [paths.vm, paths.cache] {
            XCTAssertEqual(try manager.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber, 0o700)
        }
        XCTAssertEqual(try manager.attributesOfItem(atPath: elsewhere.path)[.posixPermissions] as? NSNumber, 0o755)
        XCTAssertEqual(try Data(contentsOf: paths.disk), Data("disk".utf8))
    }

    func testTheVMMovesToAFolderAndBackWithItsDiskStillSparse() throws {
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: secrets)
        harness.handlesSignals = false
        try HarnessConfig.default.save(to: paths.config)
        FileManager.default.createFile(atPath: paths.baseDisk.path, contents: nil)
        let handle = try FileHandle(forWritingTo: paths.baseDisk)
        try handle.write(contentsOf: Data(repeating: 7, count: 4096))
        try handle.truncate(atOffset: 256 * 1024 * 1024)
        try handle.close()
        try Data("console".utf8).write(to: paths.console)
        try Data("image".utf8).write(to: paths.imageArchive)
        let allocatedBefore = Harness.allocatedSize(paths.baseDisk)
        XCTAssertLessThan(allocatedBefore, 16 * 1024 * 1024)

        let previousModels = harness.memoryModels
        var reported: [Double] = []
        let moved = try harness.moveStorage(to: elsewhere) { reported.append($0) }.get()
        XCTAssertEqual(moved.path, elsewhere.appendingPathComponent("Dictator VM").path)
        XCTAssertEqual(paths.vm.path, moved.appendingPathComponent("vm").path)
        XCTAssertFalse(harness.memoryModels === previousModels)
        XCTAssertEqual(harness.memoryModels.directory, paths.cache.appendingPathComponent("models", isDirectory: true))
        for directory in [paths.vm, paths.cache] {
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber, 0o700)
        }
        XCTAssertEqual(try harness.loadConfig().vmLocation, moved.path)
        XCTAssertEqual(HarnessPaths(root: root).storageRoot.path, moved.path, "a new start reads the location from the config")
        XCTAssertEqual(Harness.logicalSize(paths.baseDisk), 256 * 1024 * 1024)
        XCTAssertLessThan(Harness.allocatedSize(paths.baseDisk), 16 * 1024 * 1024, "the sparse disk stays sparse")
        XCTAssertEqual(try String(contentsOf: paths.console, encoding: .utf8), "console")
        XCTAssertEqual(try String(contentsOf: paths.imageArchive, encoding: .utf8), "image")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("vm").path), "the old copy is gone")
        XCTAssertEqual(reported.last, 1)
        XCTAssertTrue(paths.isProvisioned)

        guard case .failure = harness.moveStorage(to: elsewhere, progress: { _ in }) else {
            return XCTFail("moving to where it already is is refused")
        }
        _ = try harness.moveStorage(to: nil) { _ in }.get()
        XCTAssertEqual(paths.vm.path, root.appendingPathComponent("vm").path)
        XCTAssertEqual(try harness.loadConfig().vmLocation, "")
        XCTAssertEqual(Harness.logicalSize(paths.baseDisk), 256 * 1024 * 1024)
        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path), "the emptied drive folder is removed")
    }

    func testRemovingTheVMFreesItsFilesAndKeepsEverythingElse() throws {
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: secrets)
        harness.handlesSignals = false
        try HarnessConfig.default.save(to: paths.config)
        try Data(repeating: 7, count: 64 * 1024).write(to: paths.baseDisk)
        try Data(repeating: 1, count: 4096).write(to: paths.disk)
        try Data("image".utf8).write(to: paths.imageArchive)
        try Data("{}".utf8).write(to: paths.sessions)
        XCTAssertTrue(paths.isProvisioned)

        let freed = try harness.removeVM().get()
        XCTAssertGreaterThanOrEqual(freed, 64 * 1024)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.vm.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.cache.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.sessions.path), "agent sessions lived on the removed disk")
        XCTAssertFalse(paths.isProvisioned)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.config.path), "settings stay")
        XCTAssertEqual(try harness.removeVM().get(), 0, "removing again is harmless")
    }

    func testNothingStartsSetsUpOrUpdatesWhileTheVMIsBeingMoved() throws {
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: secrets)
        harness.handlesSignals = false
        try HarnessConfig.default.save(to: paths.config)
        harness.stateLock.lock()
        harness.storageMoving = true
        harness.stateLock.unlock()
        var started: Result<Void, Error>?
        harness.run(fresh: false) { started = $0 }
        guard case let .failure(error)? = started else {
            return XCTFail("the VM must not boot from a disk that is being copied")
        }
        XCTAssertEqual((error as? HarnessFailure)?.message, Harness.movingMessage)
        var provisioned: Result<Void, Error>?
        harness.provision(force: false) { provisioned = $0 }
        XCTAssertNotNil(provisioned.flatMap { if case .failure = $0 { return true } else { return nil } }, "setup waits too")
        XCTAssertFalse(harness.beginUpdate(), "and an agent update")
        harness.stateLock.lock()
        harness.storageMoving = false
        harness.updateRunning = true
        harness.stateLock.unlock()
        guard case .failure = harness.moveStorage(to: root.appendingPathComponent("elsewhere"), progress: { _ in }) else {
            return XCTFail("a move waits for a running update")
        }
        harness.endUpdate()
    }

    func testTheDriveGoingAwayAndComingBackMovesThePhase() throws {
        let location = elsewhere.appendingPathComponent("Dictator VM", isDirectory: true)
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        var config = HarnessConfig.default
        config.vmLocation = location.path
        try config.save(to: root.appendingPathComponent("config.json"))
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: secrets)
        harness.handlesSignals = false
        XCTAssertNil(paths.storageProblem)
        try FileManager.default.removeItem(at: location)
        harness.noteStorageChanged()
        XCTAssertEqual(harness.phase, .failed)
        XCTAssertTrue(harness.phaseDetail.contains("isn't connected"), harness.phaseDetail)
        XCTAssertTrue(harness.incidents.needsAttention)
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        harness.noteStorageChanged()
        XCTAssertEqual(harness.phase, .notProvisioned)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.vm.path), "the VM folders are recreated on the returning drive")
    }

    func testAMissingDriveStopsSetupInsteadOfBuildingANewVM() throws {
        var config = HarnessConfig.default
        config.vmLocation = "/Volumes/NoSuchDrive-\(UUID().uuidString.prefix(6))/Dictator VM"
        try config.save(to: root.appendingPathComponent("config.json"))
        let paths = HarnessPaths(root: root)
        let harness = try Harness(paths: paths, secrets: secrets)
        harness.handlesSignals = false
        XCTAssertNotNil(paths.storageProblem)
        var outcome: Result<Void, Error>?
        harness.provision(force: true) { outcome = $0 }
        guard case let .failure(error)? = outcome else {
            return XCTFail("setup must not start on a missing drive")
        }
        XCTAssertTrue("\(error)".contains("isn't connected"), "\(error)")
        XCTAssertEqual(harness.phase, .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.vmLocation))
        var started: Result<Void, Error>?
        harness.run(fresh: false) { started = $0 }
        guard case .failure? = started else {
            return XCTFail("the VM must not start on a missing drive")
        }
    }
}
