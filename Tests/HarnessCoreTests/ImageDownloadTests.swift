import Darwin
import Foundation
import XCTest
@testable import HarnessCore

final class FlakyDownloadProtocol: URLProtocol {
    nonisolated(unsafe) static var failuresLeft = 0
    nonisolated(unsafe) static var requests = 0
    nonisolated(unsafe) static var status = 200
    static let body = Data(repeating: 7, count: 4096)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        FlakyDownloadProtocol.requests += 1
        if FlakyDownloadProtocol.failuresLeft > 0 {
            FlakyDownloadProtocol.failuresLeft -= 1
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: FlakyDownloadProtocol.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "\(FlakyDownloadProtocol.body.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: FlakyDownloadProtocol.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ImageDownloadTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        FlakyDownloadProtocol.requests = 0
        FlakyDownloadProtocol.status = 200
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func store() -> ImageStore {
        var store = ImageStore(paths: HarnessPaths(root: root), journal: Journal(url: nil))
        store.makeSession = { delegate in
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [FlakyDownloadProtocol.self]
            return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        }
        return store
    }

    func testADroppedConnectionIsRetriedInsteadOfFailingSetup() throws {
        FlakyDownloadProtocol.failuresLeft = 2
        var store = store()
        var waited: [Int] = []
        store.retryDelay = { attempt in
            waited.append(attempt)
            return 0
        }
        let destination = root.appendingPathComponent("image.tar.xz")
        try store.download(URL(string: "https://cloud.example/image.tar.xz")!, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), FlakyDownloadProtocol.body)
        XCTAssertEqual(FlakyDownloadProtocol.requests, 3)
        XCTAssertEqual(waited, [1, 2])
    }

    func testItGivesUpAfterItsAttemptsAndAtOnceOnAMissingFile() {
        FlakyDownloadProtocol.failuresLeft = 10
        var store = store()
        store.retryDelay = { _ in 0 }
        XCTAssertThrowsError(try store.download(URL(string: "https://cloud.example/image.tar.xz")!, to: root.appendingPathComponent("a")))
        XCTAssertEqual(FlakyDownloadProtocol.requests, ImageStore.downloadAttempts)
        FlakyDownloadProtocol.failuresLeft = 0
        FlakyDownloadProtocol.requests = 0
        FlakyDownloadProtocol.status = 404
        XCTAssertThrowsError(try store.download(URL(string: "https://cloud.example/missing.tar.xz")!, to: root.appendingPathComponent("b")))
        XCTAssertEqual(FlakyDownloadProtocol.requests, 1, "a 404 isn't retried")
    }
}

final class ResumedImageDownloadTests: XCTestCase {
    func testAResumedDownloadIsKeptInsteadOfStartedOver() {
        XCTAssertTrue(ImageStore.downloadFinished(status: 200))
        XCTAssertTrue(ImageStore.downloadFinished(status: 206), "a download resumed after a network drop ends with 206; the checksum still checks it")
        XCTAssertFalse(ImageStore.downloadFinished(status: 404))
        XCTAssertFalse(ImageStore.downloadFinished(status: 0))
    }
}

final class RebuildBackupTests: XCTestCase {
    func testRebuildingASetUpVMKeepsTheAgentsDiskAside() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rebuild-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HarnessPaths(root: root)
        try FileManager.default.createDirectory(at: paths.vm, withIntermediateDirectories: true)
        let store = ImageStore(paths: paths, journal: Journal(url: nil))
        try Data("first setup".utf8).write(to: paths.disk)
        try store.keepPreviousDisk()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.diskBackup.path), "a half-made first setup isn't worth keeping")
        try Data("base".utf8).write(to: paths.baseDisk)
        try Data("the agent's files and memory".utf8).write(to: paths.disk)
        try Data("older copy".utf8).write(to: paths.diskBackup)
        try store.keepPreviousDisk()
        XCTAssertEqual(try Data(contentsOf: Harness.resetCopySlots(paths)[1]), Data("the agent's files and memory".utf8), "a rebuild never throws away a working agent's disk without a copy")
        XCTAssertEqual(try Data(contentsOf: paths.diskBackup), Data("older copy".utf8), "the disk an earlier reset kept stays too")
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.disk.path))
    }

    func testRebuildKeepsBothDisksWhenTheWorkingDiskCannotBeRenamed() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("rebuild-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let paths = HarnessPaths(root: root)
        try manager.createDirectory(at: paths.vm, withIntermediateDirectories: true)
        let store = ImageStore(paths: paths, journal: Journal(url: nil))
        let working = Data("working disk".utf8)
        let previous = Data("previous copy".utf8)
        try Data().write(to: paths.baseDisk)
        try working.write(to: paths.disk)
        try previous.write(to: paths.diskBackup)
        try XCTSkipUnless(chflags(paths.disk.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { _ = chflags(paths.disk.path, 0) }
        XCTAssertTrue(paths.isProvisioned)
        XCTAssertTrue(manager.fileExists(atPath: paths.disk.path))

        XCTAssertThrowsError(try store.keepPreviousDisk())
        XCTAssertEqual(try Data(contentsOf: paths.disk), working)
        XCTAssertEqual(try Data(contentsOf: paths.diskBackup), previous)
    }
}

final class SeedDiskTests: XCTestCase {
    func testFailedSeedBuildRemovesItsStagingFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HarnessPaths(root: root)
        try FileManager.default.createDirectory(at: paths.cache, withIntermediateDirectories: true)
        let cachedImage = Data("cached image".utf8)
        try cachedImage.write(to: paths.imageArchive)
        let store = ImageStore(paths: paths, journal: Journal(url: nil))

        XCTAssertThrowsError(try store.makeSeed(userData: "#cloud-config\nhostname: sample\n", metaData: "instance-id: fixture\n")) { error in
            guard case let HarnessError.provisioning(message) = error else {
                return XCTFail("Expected an ISO build error, got \(error)")
            }
            XCTAssertTrue(message.contains("hdiutil"))
        }
        let staging = paths.cache.appendingPathComponent("seed", isDirectory: true)
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path), "The failed build left \(remaining.count) staged items")
        XCTAssertEqual(try Data(contentsOf: paths.imageArchive), cachedImage)
    }

    func testTheFirstBootSeedIsACloudInitDiskAndLeavesNothingBehind() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("seed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = HarnessPaths(root: root)
        try FileManager.default.createDirectory(at: paths.cache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.seed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: paths.seed)
        let store = ImageStore(paths: paths, journal: Journal(url: nil))
        try store.makeSeed(userData: "#cloud-config\nhostname: agent\n", metaData: "instance-id: teleharness-test\n")
        let seed = try Data(contentsOf: paths.seed)
        XCTAssertGreaterThan(seed.count, 32 * 1024)
        XCTAssertNotNil(seed.range(of: Data("CIDATA".utf8)) ?? seed.range(of: Data("cidata".utf8)), "cloud-init finds the seed by its volume name")
        XCTAssertNotNil(seed.range(of: Data("hostname: agent".utf8)))
        XCTAssertNotNil(seed.range(of: Data("instance-id: teleharness-test".utf8)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.cache.appendingPathComponent("seed").path), "the staging folder is removed")
    }
}

final class ImageToolErrorTests: XCTestCase {
    func testAFailedToolSaysWhyInTheSetupError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tool-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = ImageStore(paths: HarnessPaths(root: root), journal: Journal(url: nil))
        let missing = root.appendingPathComponent("missing.tar.xz").path
        XCTAssertThrowsError(try store.run("/usr/bin/tar", ["-xJf", missing, "-C", root.path])) { error in
            guard case let .provisioning(message)? = error as? HarnessError else {
                return XCTFail("\(error)")
            }
            XCTAssertTrue(message.hasPrefix("/usr/bin/tar exited with 1: tar: "), message)
            XCTAssertTrue(message.contains("missing.tar.xz"), message)
        }
        XCTAssertThrowsError(try store.run("/usr/bin/false", [])) { error in
            guard case let .provisioning(message)? = error as? HarnessError else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(message, "/usr/bin/false exited with 1", "a tool that prints nothing keeps the plain message")
        }
    }
}
