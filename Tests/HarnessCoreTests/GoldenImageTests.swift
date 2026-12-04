import CryptoKit
import Foundation
import XCTest
@testable import HarnessCore

final class GoldenImageTests: XCTestCase {
    private var root: URL!
    private var paths: HarnessPaths!
    private var manifestURL: URL!
    private var source: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        paths = HarnessPaths(root: root.appendingPathComponent("home"))
        try paths.prepare()
        manifestURL = root.appendingPathComponent("release/42/manifest.json")
        source = manifestURL.deletingLastPathComponent().appendingPathComponent(GoldenImage.filename)
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func store(decoder: URL = URL(fileURLWithPath: "/usr/bin/false")) -> GoldenImage {
        GoldenImage(paths: paths, journal: Journal(url: nil), build: "42", manifest: manifestURL, decoder: decoder)
    }

    @discardableResult
    private func writeManifest(rawBytes: Int64 = (32 << 20) + 8, build: String = "42") throws -> GoldenLayer {
        let directory = source.deletingLastPathComponent()
        let inputs = directory.appendingPathComponent("inputs.json")
        try Data("[]".utf8).write(to: inputs)
        let files = try [source, inputs].map { url in
            GoldenLayer.File(path: url.lastPathComponent, bytes: try GoldenImage.size(url), sha256: try GoldenImage.digest(url))
        }
        let fp = GoldenLayer.fingerprint(files)
        let name = "dictator-golden-base-\(fp).tar"
        let target = directory.deletingLastPathComponent().appendingPathComponent("golden-base/\(fp)")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let archive = target.appendingPathComponent(name)
        let tar = try GoldenImage.process(URL(fileURLWithPath: "/usr/bin/tar"), ["-cf", archive.path, "-C", directory.path] + files.map(\.path))
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        let layer = GoldenLayer(name: "golden-base", fingerprint: fp, baseFingerprint: nil, rawBytes: rawBytes, files: files, archive: .init(name: name, bytes: try GoldenImage.size(archive), sha256: try GoldenImage.digest(archive)))
        try Data("{}".utf8).write(to: target.appendingPathComponent("dictator-golden-base-\(fp).json"))
        try JSONEncoder().encode(GoldenCatalog(build: build, layers: [layer.name: layer])).write(to: manifestURL)
        return layer
    }

    func testChannelPairBeforeSocketAndHTTPSAndPersistentFingerprintCache() throws {
        try Data([1, 2, 3]).write(to: source)
        let layer = try writeManifest()
        let directory = manifestURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(layer.directory)
        var image = store()
        let shared = try XCTUnwrap(image.sharedAssets).appendingPathComponent(layer.directory)
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        var requests = [String]()
        image.fetchFromTelegram = { name, fingerprint, progress in
            requests.append(name)
            XCTAssertEqual(fingerprint, layer.fingerprint)
            progress(1, 2)
            do { try FileManager.default.moveItem(at: directory, to: shared) } catch { XCTFail("\(error)") }
            return .ready
        }
        let (_, first) = try image.asset("golden-base")
        XCTAssertEqual(requests, ["golden-base"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.appendingPathComponent(layer.archive.name).path))
        try FileManager.default.removeItem(at: first)
        _ = try image.asset("golden-base")
        XCTAssertEqual(requests.count, 1)
        try FileManager.default.removeItem(at: shared)
        _ = try image.asset("golden-base")
        XCTAssertEqual(requests.count, 1)
    }

    func testATamperedSharedArchiveIsSkippedForTelegramAndThenTheMirror() throws {
        try Data([1, 2, 3]).write(to: source)
        let layer = try writeManifest()
        var image = store()
        let shared = try XCTUnwrap(TelegramAssets.archive(image.sharedAssets, name: layer.name, fingerprint: layer.fingerprint))
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 9, count: Int(layer.archive.bytes)).write(to: shared)
        var asked = 0
        image.fetchFromTelegram = { _, _, _ in
            asked += 1
            return .ready
        }
        let (_, archive) = try image.asset("golden-base")
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(try GoldenImage.digest(archive), layer.archive.sha256, "the mirror's copy, checked against the catalog")
        image.fetchFromTelegram = { _, _, _ in .failed("no post") }
        try FileManager.default.removeItem(at: archive)
        let mirror = manifestURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(layer.directory + "/" + layer.archive.name)
        try Data(repeating: 8, count: Int(layer.archive.bytes)).write(to: mirror)
        XCTAssertThrowsError(try image.asset("golden-base"), "nothing that doesn't match the catalog is ever used")
    }

    func testPacksAreRequestedFromTelegramAsSoonAsTheBaseIsReady() throws {
        let harness = try Harness(paths: paths, secrets: SecretStore(service: "org.telegram.golden.tests.\(getpid())"))
        harness.handlesSignals = false
        let pack = GoldenLayer(name: "memory-pack", fingerprint: "0123456789abcdef", baseFingerprint: "fedcba9876543210", rawBytes: nil, files: [], archive: .init(name: "dictator-memory-pack-0123456789abcdef.tar", bytes: 10, sha256: String(repeating: "a", count: 64)))
        try JSONEncoder().encode(GoldenCatalog(build: "42", layers: ["memory-pack": pack])).write(to: manifestURL)
        _ = harness.broker.next(wait: 0)
        harness.askTelegramForPacks(store(), base: "1111111111111111")
        XCTAssertNil(harness.broker.next(wait: 0.5), "a pack for another base is never asked for")
        harness.askTelegramForPacks(store(), base: "fedcba9876543210")
        let request = try XCTUnwrap(harness.broker.next(wait: 3))
        XCTAssertEqual(request.action, "assets.fetch")
        let params = try XCTUnwrap(JSONSerialization.jsonObject(with: request.paramsJSON) as? [String: Any])
        XCTAssertEqual(params["name"] as? String, "memory-pack")
        XCTAssertEqual(params["fingerprint"] as? String, "0123456789abcdef")
        XCTAssertTrue(harness.broker.complete(id: request.id, result: .success(Data("{}".utf8))))
    }

    func testAPackInstallThatAQuitCutOffIsConfiguredAndTriedAgain() throws {
        let plugins = [HarnessPlugins.memoryId, HarnessPlugins.toolboxId].compactMap(HarnessPlugins.plugin(id:))
        let script = GoldenPacks.script(plugins)
        let repair = try XCTUnwrap(script.range(of: "configure_interrupted() { flock /run/harness-apt.lock dpkg --configure -a || true; }"))
        let first = try XCTUnwrap(script.range(of: "configure_interrupted\n  if ! bash install.sh; then"), "dpkg refuses every install until the interrupted one is configured")
        let again = try XCTUnwrap(script.range(of: "then\n    configure_interrupted\n    bash install.sh\n  fi"), "dpkg --skip-same-version skips the packages the quit left unpacked, so their dependents fail once; configuring everything and installing again finishes it")
        XCTAssertLessThan(repair.lowerBound, first.lowerBound)
        XCTAssertLessThan(first.lowerBound, again.lowerBound)
        XCTAssertTrue(script.contains("golden: the $id pack didn't install: "), "the journal says why a pack fell back to the slow installer")
        for pack in ["memory-pack", "toolbox-pack"] {
            let installScript = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../scripts/golden/\(pack)/install.sh").standardized, encoding: .utf8)
            XCTAssertTrue(installScript.contains("flock /run/harness-apt.lock dpkg --skip-same-version --install"), "\(pack) takes the same lock, so the repair never races its install")
        }
    }

    func testHashingABigArchiveKeepsMemoryFlat() throws {
        let big = root.appendingPathComponent("big.tar")
        XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: 384 << 20)
        try handle.close()
        func peak() -> Int {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return usage.ru_maxrss
        }
        let before = peak()
        _ = try GoldenImage.digest(big)
        XCTAssertLessThan(peak() - before, 64 << 20, "a chunk is released before the next one is read")
    }

    func testABuildWithoutACatalogNeverTrustsTheNetwork() throws {
        let image = GoldenImage(paths: paths, journal: Journal(url: nil), build: "42", decoder: URL(fileURLWithPath: "/usr/bin/false"))
        XCTAssertNil(image.catalogURL)
        XCTAssertFalse(image.trustsRemoteCatalog)
        XCTAssertThrowsError(try image.asset("golden-base")) { error in
            XCTAssertEqual((error as? HarnessFailure)?.message, "This Dictator build carries no golden catalog")
        }
    }

    func testWrongBuildAndCorruptionPreserveWorkingDisk() throws {
        let old = Data("working disk".utf8)
        try old.write(to: paths.disk)
        try Data([1, 2]).write(to: source)
        try writeManifest(build: "41")
        XCTAssertThrowsError(try store().asset("golden-base"))
        let layer = try writeManifest()
        let archive = manifestURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(layer.directory + "/" + layer.archive.name)
        let bytes = try GoldenImage.size(archive)
        try Data(repeating: 1, count: Int(bytes)).write(to: archive)
        XCTAssertThrowsError(try store().prepare(sizeGB: 1))
        XCTAssertEqual(try Data(contentsOf: paths.disk), old)
        XCTAssertFalse(paths.isProvisioned)
    }

    func testIncompatibleBaseRejectedBeforeRequest() throws {
        try Data([1, 2]).write(to: source)
        let layer = try writeManifest()
        XCTAssertThrowsError(try layer.validate(name: "memory-pack", base: "abc"))
        var image = store()
        image.fetchFromTelegram = { _, _, _ in XCTFail("Requested incompatible asset"); return .failed("asked") }
        XCTAssertThrowsError(try image.asset("golden-base", base: "0123456789abcdef"))
    }

    func testSparseDecodeWithTrailingSizeValidation() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [package.appendingPathComponent(".build/golden-zstd-1.5.7/dictator-unzstd").path, "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"]
        guard let decoder = candidates.first(where: FileManager.default.isExecutableFile) else { throw XCTSkip("Run scripts/golden-decoder.sh for the decoder integration test") }
        let image = store(decoder: URL(fileURLWithPath: decoder))
        var frame = Data([0x28, 0xb5, 0x2f, 0xfd, 0, 0x38])
        frame.append(contentsOf: [0x20, 0, 0])
        frame.append(Data("Here".utf8))
        for _ in 0..<256 { frame.append(contentsOf: [2, 0, 16, 0]) }
        frame.append(contentsOf: [0x21, 0, 0])
        frame.append(Data("Done".utf8))
        try frame.write(to: source)
        try writeManifest(rawBytes: ((32 << 20) + 8) + 1)
        let format = try XCTUnwrap(VMStorage.Volume.inspect(root).name)
        XCTAssertThrowsError(try image.prepare(sizeGB: 0)) { error in
            let message = HarnessMessage.diagnostic(error)
            XCTAssertTrue(message.contains("golden-working.raw.partial"))
            XCTAssertTrue(message.contains("33554441"))
            XCTAssertTrue(message.contains("33554440"))
            XCTAssertTrue(message.contains(format))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.disk.path))
        try writeManifest()
        _ = try image.prepare(sizeGB: 1)
        XCTAssertEqual(try GoldenImage.size(paths.disk), 1 << 30)
        let handle = try FileHandle(forReadingFrom: paths.disk)
        defer { try? handle.close() }
        XCTAssertEqual(try handle.read(upToCount: 4), Data("Here".utf8))
        try handle.seek(toOffset: ((32 << 20) + 8) - 4)
        XCTAssertEqual(try handle.read(upToCount: 8), Data("Done".utf8) + Data(repeating: 0, count: 4))
        var info = stat()
        XCTAssertEqual(stat(paths.disk.path, &info), 0)
        XCTAssertLessThan(info.st_blocks * 512, 1 << 20)
    }

    func testDecoderWriteFailureLogsItsReasonAndKeepsTheWorkingDisk() throws {
        try Data("working".utf8).write(to: paths.disk)
        try Data([1, 2, 3]).write(to: source)
        try writeManifest(rawBytes: 12)
        let decoder = root.appendingPathComponent("decoder")
        try Data("#!/bin/sh\nprintf xx > \"$6\"\necho 'No space left on device' >&2\nexit 42\n".utf8).write(to: decoder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: decoder.path)
        let journal = Journal(url: paths.journal)
        let image = GoldenImage(paths: paths, journal: journal, build: "42", manifest: manifestURL, decoder: decoder)
        XCTAssertThrowsError(try image.prepare(sizeGB: 0))
        journal.flush()
        let log = try String(contentsOf: paths.journal, encoding: .utf8)
        let format = try XCTUnwrap(VMStorage.Volume.inspect(root).name)
        for detail in ["golden-working.raw.partial", "was 2", "expected 12", format, "42", "No space left on device"] {
            XCTAssertTrue(log.contains(detail), detail)
        }
        XCTAssertEqual(try Data(contentsOf: paths.disk), Data("working".utf8))
    }

    func testGoldenSetupAfterUninstallAndMoveToAnEmptyFolder() throws {
        let harness = try Harness(paths: paths, secrets: SecretStore(service: "org.telegram.agent-harness.tests.storage"))
        try HarnessConfig.default.save(to: paths.config)
        try Data("previous disk".utf8).write(to: paths.baseDisk)
        _ = try harness.removeVM().get()
        _ = try harness.moveStorage(to: root.appendingPathComponent("new location")) { _ in }.get()
        let decoder = root.appendingPathComponent("decoder")
        try Data("#!/bin/sh\ncat > \"$6\"\n".utf8).write(to: decoder)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: decoder.path)
        try Data("fixture disk".utf8).write(to: source)
        try writeManifest(rawBytes: try GoldenImage.size(source))
        _ = try store(decoder: decoder).prepare(sizeGB: 0)
        XCTAssertEqual(try Data(contentsOf: paths.disk), Data("fixture disk".utf8))
    }

    func testStallRetriesFromPartialAndUpdatesBytes() throws {
        var image = store()
        image.stallTimeout = 1.25
        image.curlTool = root.appendingPathComponent("curl")
        let script = """
        #!/bin/sh
        while [ "$1" != --output ]; do shift; done
        file=$2
        shift 2
        [ "$1" = --continue-at ] && [ "$2" = - ] || exit 2
        if [ -s "$file" ]; then
            printf cd >> "$file"
        else
            printf ab > "$file"
            exec /bin/sleep 15
        fi
        """
        try script.write(to: image.curlTool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: image.curlTool.path)
        var progress = [Int64]()
        image.progress = { bytes, total in progress.append(bytes); XCTAssertEqual(total, 4) }
        let output = root.appendingPathComponent("image.part")
        let start = ProcessInfo.processInfo.systemUptime
        try image.download(URL(string: "https://example.invalid/image")!, to: output, bytes: 4)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 8)
        XCTAssertEqual(try Data(contentsOf: output), Data("abcd".utf8))
        XCTAssertTrue(progress.contains(2))
        XCTAssertEqual(progress.last, 4)
    }

    func testASecondInterruptedTransferGivesUpAndKeepsThePartialFile() throws {
        var image = store()
        image.curlTool = root.appendingPathComponent("interrupted")
        let script = """
        #!/bin/sh
        while [ "$1" != --output ]; do shift; done
        printf a >> "$2"
        exit 18
        """
        try script.write(to: image.curlTool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: image.curlTool.path)
        let output = root.appendingPathComponent("image.part")
        XCTAssertThrowsError(try image.download(URL(string: "https://example.invalid/image")!, to: output, bytes: 8))
        XCTAssertEqual(try Data(contentsOf: output), Data("aa".utf8))
    }

    func testChannelsAndGoldenTimeEstimate() {
        XCTAssertEqual(GoldenImage.feed(build: "42", beta: false).absoluteString, "https://osx.telegram.org/updates/dictator-golden/42/manifest.json")
        XCTAssertEqual(GoldenImage.feed(build: "42", beta: true).absoluteString, "https://osx.telegram.org/updates/beta/dictator-golden/42/manifest.json")
        var progress = SetupProgress(background: HarnessPlugins.defaults)
        progress.beginGolden()
        XCTAssertEqual(SetupProgress.goldenMinutes, 3)
        XCTAssertEqual(progress.visibleSteps.map(\.step), [.download, .unpack, .boot, .toolbox, .memory, .start])
        XCTAssertLessThan(progress.remaining(), 180)
    }

    func testTheGoldenBaseRecipesStayThoseOfThePublishedBase() {
        func sha256(_ text: String) -> String {
            return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        XCTAssertEqual(sha256(GuestScripts.userData(config: .default, hermes: GoldenBuilder.release, golden: true)), "c012fe40e46ffce8ac396aca2116ea6877eb0025f2f67a0538d4c378f347276b")
        XCTAssertEqual(sha256(GoldenGuest.seal), "3a83a690216ca958aed63417ac64171812f3e00d45ad29acd5cb4964db1b9016")
        XCTAssertEqual(sha256(GuestScripts.bootstrap(config: .default, agentAPIKey: "")), "cb483f24ac6fe7407587b5f0578da7431e02e53c9cdebee4b2096529945c3656", "new tools reach the guard through Dictator and retired skills through repair_skills.py, so the published base keeps serving")
        XCTAssertEqual(GuestGuardPlugin.digest(GuestGuardPlugin.initModule), "c90ef71ab62bdc5f66e09bd46d910de5c83d111168bfb06b2699d324d55f8c0a")
    }
}
