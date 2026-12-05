import CryptoKit
import XCTest
@testable import HarnessCore

final class MemoryModelTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("memory-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func store(_ files: [MemoryModelFile], sources: [String]) -> MemoryModelStore {
        let store = MemoryModelStore(directory: root.appendingPathComponent("cache"), journal: Journal(url: nil))
        store.files = files
        store.sources = { file in MemoryModels.sources(file, override: sources) }
        store.stallTimeout = 5
        return store
    }

    private func wait(_ store: MemoryModelStore) -> MemoryModelStore.State {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            switch store.state {
            case .ready, .failed: return store.state
            default: usleep(50_000)
            }
        }
        return store.state
    }

    func testHuggingFaceIsTheDownloadSourceAtAPinnedRevision() {
        let file = MemoryModels.files[0]
        XCTAssertEqual(MemoryModels.sources(file, override: nil).map(\.absoluteString), [
            "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/model_qint8_avx512_vnni.onnx"
        ])
        XCTAssertEqual(MemoryModels.files.count, 7)
        XCTAssertEqual(MemoryModels.totalBytes, 243_973_794)
        XCTAssertTrue(MemoryModels.files.allSatisfy { $0.sha256.count == 64 && $0.upstream.hasPrefix("https://huggingface.co/") && $0.upstream.contains("/resolve/") && !$0.upstream.contains("/resolve/main/") }, "every source is pinned to a revision")
        let manifest = MemoryModels.manifest()
        XCTAssertEqual((manifest["files"] as? [[String: Any]])?.count, 7)
    }

    func testThePublishingScriptPacksExactlyTheseFiles() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: package.appendingPathComponent("scripts/pack-memory-models.py"), encoding: .utf8)
        XCTAssertTrue(script.contains("NAME = \"\(MemoryModels.assetName)\""))
        XCTAssertTrue(script.contains(MemoryModels.embeddingUpstream) && script.contains(MemoryModels.rerankerUpstream))
        for file in MemoryModels.files {
            let upstream = file.upstream.hasPrefix(MemoryModels.embeddingUpstream) ? "EMBEDDING + \"\(file.name)\"" : "RERANKER + \"\(file.name)\""
            XCTAssertTrue(script.contains("(\"\(file.path)\", \(upstream), \(file.bytes), \"\(file.sha256)\")"), file.path)
        }
        XCTAssertEqual(script.components(separatedBy: "    (\"").count - 1, MemoryModels.files.count)
    }

    func testADeadSourceFallsThroughAndTheFileIsVerified() throws {
        let content = Data("search model weights".utf8)
        let good = root.appendingPathComponent("good/emb", isDirectory: true)
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        try content.write(to: good.appendingPathComponent("model.onnx"))
        let file = MemoryModelFile(model: "emb", name: "model.onnx", bytes: Int64(content.count), sha256: hash(content), upstream: "")
        let models = store([file], sources: [root.appendingPathComponent("missing").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")), root.appendingPathComponent("good").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))])
        XCTAssertNil(models.url(for: "emb/model.onnx"), "nothing is served before it is verified")
        models.start()
        XCTAssertEqual(wait(models), .ready)
        let served = try XCTUnwrap(models.url(for: "emb/model.onnx"))
        XCTAssertEqual(try Data(contentsOf: served), content)
        XCTAssertNil(models.url(for: "emb/other.bin"), "only listed files are served")
        let again = store([file], sources: [])
        again.start()
        XCTAssertEqual(wait(again), .ready, "a verified copy on this Mac needs no download")
    }

    func testAModelFolderLeftWithoutSearchPermissionIsOpenedAgain() throws {
        let content = Data("weights from the updates channel".utf8)
        let shared = try sharedPair(["emb/model.onnx": content])
        let file = MemoryModelFile(model: "emb", name: "model.onnx", bytes: Int64(content.count), sha256: hash(content), upstream: "")
        let folder = root.appendingPathComponent("cache/emb")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.path)
        let models = MemoryModelStore(directory: root.appendingPathComponent("cache"), shared: shared, journal: Journal(url: nil))
        models.files = [file]
        models.sources = { _ in [] }
        models.start()
        XCTAssertEqual(wait(models), .ready, "a folder an older Dictator made while a socket bind had narrowed the umask is usable again")
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(mode & 0o700, 0o700)
    }

    func testFilesTelegramAlreadyDownloadedAreTakenFirst() throws {
        let content = Data("weights from the updates channel".utf8)
        let shared = try sharedPair(["emb/model.onnx": content, "emb/other.bin": Data("tampered".utf8)])
        let good = MemoryModelFile(model: "emb", name: "model.onnx", bytes: Int64(content.count), sha256: hash(content), upstream: "")
        let models = MemoryModelStore(directory: root.appendingPathComponent("cache"), shared: shared, journal: Journal(url: nil))
        models.files = [good]
        models.sources = { _ in [] }
        models.start()
        XCTAssertEqual(wait(models), .ready)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(models.url(for: "emb/model.onnx"))), content)
        let wrong = MemoryModelFile(model: "emb", name: "other.bin", bytes: 8, sha256: String(repeating: "1", count: 64), upstream: "")
        let strict = MemoryModelStore(directory: root.appendingPathComponent("cache2"), shared: shared, journal: Journal(url: nil))
        strict.files = [wrong]
        strict.sources = { _ in [] }
        strict.start()
        guard case .failed = wait(strict) else {
            return XCTFail("a shared file that doesn't match the built-in checksum is never used")
        }
    }

    private func sharedPair(_ contents: [String: Data], links: [String: String] = [:], fingerprint: String = "0123456789abcdef") throws -> URL {
        let staging = root.appendingPathComponent("pack-\(UUID().uuidString)", isDirectory: true)
        for (path, data) in contents {
            let file = staging.appendingPathComponent("memory-models/\(path)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file)
        }
        for (path, target) in links {
            let file = staging.appendingPathComponent("memory-models/\(path)")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: file.path, withDestinationPath: target)
        }
        let shared = root.appendingPathComponent("telegram-assets/memory-models/\(fingerprint)", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        let archive = shared.appendingPathComponent(TelegramAssets.archiveName(name: "memory-models", fingerprint: fingerprint))
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cf", archive.path, "-C", staging.path, "memory-models"]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        try FileManager.default.removeItem(at: staging)
        return shared
    }

    private func store(_ files: [MemoryModelFile], sources: [String], shared: URL?) -> MemoryModelStore {
        let store = MemoryModelStore(directory: root.appendingPathComponent("cache-\(UUID().uuidString)"), shared: shared, journal: Journal(url: nil))
        store.files = files
        store.sources = { file in MemoryModels.sources(file, override: sources) }
        store.stallTimeout = 5
        return store
    }

    func testTelegramIsAskedFirstItsProgressShowsAndDictatorUnpacksTheArchive() throws {
        let content = Data("weights Telegram fetched".utf8)
        let file = MemoryModelFile(model: "emb", name: "model.onnx", bytes: Int64(content.count), sha256: hash(content), upstream: "")
        let shared = root.appendingPathComponent("telegram-assets/memory-models/0123456789abcdef", isDirectory: true)
        let models = store([file], sources: [], shared: shared)
        var asked = 0
        var progress: [Int64] = []
        let lock = NSLock()
        models.onChange = { state in
            if case let .downloading(bytes, _) = state {
                lock.lock()
                progress.append(bytes)
                lock.unlock()
            }
        }
        models.fetchFromTelegram = { report in
            asked += 1
            report(50, 100)
            XCTAssertEqual(try? self.sharedPair(["emb/model.onnx": content]), shared)
            report(100, 100)
            return .ready
        }
        models.start()
        XCTAssertEqual(wait(models), .ready)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(models.url(for: "emb/model.onnx"))), content)
        lock.lock()
        XCTAssertTrue(progress.contains(Int64(content.count) / 2), "Telegram's progress is the row's progress: \(progress)")
        lock.unlock()
        let again = store([file], sources: [], shared: shared)
        again.fetchFromTelegram = { _ in
            XCTFail("an archive already in the shared folder is used without asking")
            return .failed("asked")
        }
        again.start()
        XCTAssertEqual(wait(again), .ready)
        let staging = try FileManager.default.contentsOfDirectory(atPath: again.directory.path).filter { $0.hasPrefix(".telegram-") }
        XCTAssertEqual(staging, [], "the unpacked copy is removed")
    }

    func testArchiveFailureIncludesTarDiagnosticMemberSizeAndVolumeInTheJournal() throws {
        let shared = try sharedPair(["emb/other": Data([0])])
        let log = root.appendingPathComponent("journal.log")
        let journal = Journal(url: log)
        let models = MemoryModelStore(directory: root.appendingPathComponent("cache"), shared: shared, journal: journal)
        let file = MemoryModelFile(model: "emb", name: "expected.onnx", bytes: 12, sha256: "", upstream: "")
        XCTAssertEqual(models.adoptShared([file]), [file])
        journal.flush()
        let detail = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(detail.contains("tar exited with status"))
        XCTAssertTrue(detail.contains("expected.onnx"))
        XCTAssertTrue(detail.contains("expected 12"))
        XCTAssertTrue(detail.contains("unknown"))
        XCTAssertTrue(detail.contains(try XCTUnwrap(VMStorage.Volume.inspect(root).name)))
    }

    func testModelArchiveReportsInsufficientSpaceBeforeRunningTar() throws {
        let shared = try sharedPair(["emb/test": Data([0])])
        let log = root.appendingPathComponent("journal.log")
        let journal = Journal(url: log)
        let models = MemoryModelStore(directory: root.appendingPathComponent("cache"), shared: shared, journal: journal)
        let file = MemoryModelFile(model: "emb", name: "test", bytes: .max, sha256: "", upstream: "")
        XCTAssertEqual(models.adoptShared([file]), [file])
        journal.flush()
        let detail = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(detail.contains("bytes free"))
        XCTAssertTrue(detail.contains(try XCTUnwrap(VMStorage.Volume.inspect(root).name)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: models.directory.path))
    }

    func testATamperedOrLinkedArchiveIsNeverAdopted() throws {
        let content = Data("weights from huggingface".utf8)
        let good = root.appendingPathComponent("hf/emb", isDirectory: true)
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        try content.write(to: good.appendingPathComponent("model.onnx"))
        let file = MemoryModelFile(model: "emb", name: "model.onnx", bytes: Int64(content.count), sha256: hash(content), upstream: "")
        let source = root.appendingPathComponent("hf").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let tampered = try sharedPair(["emb/model.onnx": Data(repeating: 7, count: content.count)])
        let models = store([file], sources: [], shared: tampered)
        models.start()
        guard case .failed = wait(models) else {
            return XCTFail("a tampered archive is never adopted")
        }
        try FileManager.default.removeItem(at: root.appendingPathComponent("telegram-assets"))
        let linked = try sharedPair([:], links: ["emb/model.onnx": good.appendingPathComponent("model.onnx").path])
        let viaLink = store([file], sources: [], shared: linked)
        viaLink.start()
        guard case .failed = wait(viaLink) else {
            return XCTFail("a link in the archive is never followed")
        }
        let fallback = store([file], sources: [source], shared: linked)
        fallback.start()
        XCTAssertEqual(wait(fallback), .ready)
        XCTAssertFalse(TelegramAssets.isMember("memory-models/../x"))
        XCTAssertFalse(TelegramAssets.isMember("/etc/passwd"))
        XCTAssertFalse(TelegramAssets.extract(linked, members: ["../escape"], into: root))
    }

    func testATelegramThatFailsOrIsAwayFallsBackToTheDownload() throws {
        let content = Data("weights from huggingface".utf8)
        let good = root.appendingPathComponent("hf/emb", isDirectory: true)
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        try content.write(to: good.appendingPathComponent("model.onnx"))
        let file = MemoryModelFile(model: "emb", name: "model.onnx", bytes: Int64(content.count), sha256: hash(content), upstream: "")
        let source = root.appendingPathComponent("hf").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let failing = store([file], sources: [source], shared: root.appendingPathComponent("telegram-assets/memory-models/0123456789abcdef"))
        failing.fetchFromTelegram = { _ in .failed("no post with the models") }
        failing.start()
        XCTAssertEqual(wait(failing), .ready)
        let readyButEmpty = store([file], sources: [source], shared: root.appendingPathComponent("telegram-assets/memory-models/0123456789abcdef"))
        readyButEmpty.fetchFromTelegram = { _ in .ready }
        readyButEmpty.start()
        XCTAssertEqual(wait(readyButEmpty), .ready, "a ready report without the archive falls back")
        let away = store([file], sources: [source], shared: nil)
        away.start()
        XCTAssertEqual(wait(away), .ready)
    }

    func testTelegramsProgressIsReadStrictlyAndWaitedOnWithAStallLimit() {
        XCTAssertEqual(TelegramAssetProgress(["name": "memory-models", "state": "ready", "bytes": 10, "total": 10])?.state, .ready)
        XCTAssertNil(TelegramAssetProgress(["name": "memory-models", "state": "done"]))
        XCTAssertNil(TelegramAssetProgress(["name": "../x", "state": "ready"]))
        XCTAssertNil(TelegramAssetProgress(["name": "Memory", "state": "ready"]))
        XCTAssertNil(TelegramAssetProgress(["name": "memory-models", "state": "ready", "fingerprint": "../../x"])?.fingerprint)
        let assets = TelegramAssets()
        assets.poll = 0.02
        var heard: [String] = []
        assets.listen("memory-models") { heard.append($0.name) }
        XCTAssertTrue(assets.progress(["name": "memory-models", "state": "downloading", "bytes": 1, "total": 2]))
        XCTAssertTrue(assets.progress(["name": "toolbox-pack", "state": "downloading"]))
        XCTAssertEqual(heard, ["memory-models"])
        assets.forget("toolbox-pack")
        XCTAssertEqual(assets.wait(name: "toolbox-pack", fingerprint: "0123456789abcdef", stall: 0.2) { _, _ in }, .failed("Telegram didn't start the download"))
        assets.progress(["name": "toolbox-pack", "fingerprint": "0000000000000000", "state": "ready"])
        XCTAssertEqual(assets.wait(name: "toolbox-pack", fingerprint: "0123456789abcdef", stall: 0.2) { _, _ in }, .failed("Telegram didn't start the download"), "another fingerprint's progress is ignored")
        assets.progress(["name": "toolbox-pack", "fingerprint": "0123456789abcdef", "state": "downloading", "bytes": 5, "total": 10])
        var seen: [Int64] = []
        XCTAssertEqual(assets.wait(name: "toolbox-pack", fingerprint: "0123456789abcdef", stall: 0.2) { bytes, _ in seen.append(bytes) }, .failed("Telegram's download stalled at 5 bytes"))
        XCTAssertEqual(seen, [5])
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
            assets.progress(["name": "toolbox-pack", "fingerprint": "0123456789abcdef", "state": "ready", "bytes": 10, "total": 10])
        }
        XCTAssertEqual(assets.wait(name: "toolbox-pack", fingerprint: "0123456789abcdef", stall: 2) { _, _ in }, .ready)
        assets.progress(["name": "toolbox-pack", "state": "failed", "error": "no post"])
        XCTAssertEqual(assets.wait(name: "toolbox-pack", fingerprint: "0123456789abcdef", stall: 2) { _, _ in }, .failed("no post"))
    }

    func testTheFingerprintNamesTheExactFileSet() {
        XCTAssertEqual(MemoryModels.fingerprint, "ec5b35dcd0c467c1", "the channel post is named after it; scripts/pack-memory-models.py computes the same value")
        XCTAssertEqual(MemoryModels.fingerprint, TelegramAssets.fingerprint(MemoryModels.files.reversed().map { (path: $0.path, bytes: $0.bytes, sha256: $0.sha256) }), "order doesn't matter")
        XCTAssertEqual(MemoryModels.fingerprint, GoldenLayer.fingerprint(MemoryModels.files.map { GoldenLayer.File(path: $0.path, bytes: $0.bytes, sha256: $0.sha256) }), "one rule for every asset")
        let request = TelegramAssets.request(name: MemoryModels.assetName, fingerprint: MemoryModels.fingerprint, build: 283700)
        XCTAssertEqual(request["name"] as? String, "memory-models")
        XCTAssertEqual(request["fingerprint"] as? String, MemoryModels.fingerprint)
        XCTAssertEqual(TelegramAssets.fetchEvent, "assets.fetch")
        XCTAssertEqual(TelegramAssets.archive(URL(fileURLWithPath: "/g/AgentHarness/assets"), name: "memory-models", fingerprint: "0123456789abcdef")?.path, "/g/AgentHarness/assets/memory-models/0123456789abcdef/dictator-memory-models-0123456789abcdef.tar")
        XCTAssertNil(TelegramAssets.folder(URL(fileURLWithPath: "/g"), name: "memory-models", fingerprint: "../../../etc"))
    }

    func testTheConnectedTelegramIsAskedByNameFingerprintAndBuild() throws {
        let home = root.appendingPathComponent("home")
        let harness = try Harness(paths: HarnessPaths(root: home), secrets: SecretStore(service: "org.telegram.agent-harness.tests.\(getpid())"))
        harness.handlesSignals = false
        harness.telegramAssets.poll = 0.05
        let broker = harness.broker
        _ = broker.next(wait: 0)
        let finished = expectation(description: "the fetch finished")
        var outcome: TelegramAssets.Outcome?
        var bytes: [Int64] = []
        DispatchQueue.global().async {
            outcome = harness.fetchFromTelegram("toolbox-pack", fingerprint: "0123456789abcdef", stall: 5) { received, _ in bytes.append(received) }
            finished.fulfill()
        }
        let request = try XCTUnwrap(broker.next(wait: 3))
        XCTAssertEqual(request.action, "assets.fetch")
        let params = try XCTUnwrap(JSONSerialization.jsonObject(with: request.paramsJSON) as? [String: Any])
        XCTAssertEqual(params["name"] as? String, "toolbox-pack")
        XCTAssertEqual(params["fingerprint"] as? String, "0123456789abcdef")
        XCTAssertNotNil(params["build"] as? Int)
        XCTAssertTrue(broker.complete(id: request.id, result: .success(Data("{}".utf8))))
        harness.telegramAssets.progress(["name": "toolbox-pack", "fingerprint": "0123456789abcdef", "state": "downloading", "bytes": 3, "total": 9])
        Thread.sleep(forTimeInterval: 0.3)
        harness.telegramAssets.progress(["name": "toolbox-pack", "fingerprint": "0123456789abcdef", "state": "ready", "bytes": 9, "total": 9])
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(outcome, .ready)
        XCTAssertEqual(bytes, [3])
    }

    func testAFileThatDoesntMatchItsChecksumIsAClearFailure() throws {
        let good = root.appendingPathComponent("bad/emb", isDirectory: true)
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: true)
        try Data("tampered".utf8).write(to: good.appendingPathComponent("model.onnx"))
        let file = MemoryModelFile(model: "emb", name: "model.onnx", bytes: 8, sha256: String(repeating: "0", count: 64), upstream: "")
        let models = store([file], sources: [root.appendingPathComponent("bad").absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))])
        var changes: [MemoryModelStore.State] = []
        let lock = NSLock()
        models.onChange = { state in
            lock.lock()
            changes.append(state)
            lock.unlock()
        }
        models.start()
        guard case let .failed(reason) = wait(models) else {
            return XCTFail("a wrong file is never served")
        }
        XCTAssertEqual(reason, "the search models couldn't be downloaded from Telegram or huggingface.co: the file didn't match its checksum")
        XCTAssertTrue(models.state.guestStatus.hasPrefix("failed the search models"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: models.location(file).path))
        lock.lock()
        XCTAssertTrue(changes.contains { if case .downloading = $0 { return true } else { return false } })
        lock.unlock()
    }

    func testTheGuestTakesTheModelsFromDictatorAndStaysOffline() throws {
        let script = HarnessPlugins.memory.installScript
        for file in MemoryModels.files {
            XCTAssertTrue(script.contains("/harness/models/files/\(file.path) -o \"$model_stage/models/\(file.path)\""), file.path)
            XCTAssertTrue(script.contains("echo \"\(file.sha256)  $model_stage/models/\(file.path)\" | sha256sum -c --status"), file.path)
        }
        XCTAssertTrue(script.contains("/harness/models/status"))
        XCTAssertTrue(script.contains("fail \"${state#failed }\""), "a failed download ends the install at once with Dictator's reason")
        for line in HarnessPlugins.offlineEnvironment {
            XCTAssertTrue(script.contains(GuestScripts.shellQuote(line)), line)
        }
        XCTAssertTrue(HarnessPlugins.offlineEnvironment.contains("HF_HUB_OFFLINE=1"))
        XCTAssertTrue(script.contains("UV_HTTP_TIMEOUT=30"), "uv gives up on a silent connection")
        XCTAssertTrue(script.contains("stage=pip bytes=${cache:-0} total=\(HarnessPlugins.hindsightPackageBytes)"), "the package step reports real progress")
        XCTAssertTrue(script.contains("if [ \"$quiet\" -ge \(Int(HarnessPlugins.packageStall)) ]; then"), "a stalled package download is retried")
        let models = script.range(of: "/harness/models/status")!
        let start = script.range(of: "systemctl restart harness-hindsight.service")!
        XCTAssertLessThan(models.lowerBound, start.lowerBound, "Hindsight starts with its models already in place")
    }

    func testMissingHostModelsAreDownloadedByTheInstallerBeforeHindsightStarts() throws {
        let script = HarnessPlugins.memory.installScript
        let modelScript = HarnessPlugins.modelScript
        let download = try XCTUnwrap(script.range(of: modelScript))
        let start = try XCTUnwrap(script.range(of: "systemctl restart harness-hindsight.service"))
        XCTAssertLessThan(download.upperBound, start.lowerBound)
        XCTAssertTrue(modelScript.contains(#"/harness/models/status 2>/dev/null) || { state=""; break; }"#))
        XCTAssertTrue(modelScript.contains(#"if [ "$state" = ready ]; then"#))
        XCTAssertFalse(modelScript.contains("runuser"))
        XCTAssertFalse(modelScript.contains("su hindsight"))
        for file in MemoryModels.files {
            XCTAssertTrue(modelScript.contains("curl -fsSL --retry 3 --connect-timeout 20 --max-time 900 \(GuestScripts.shellQuote(file.upstream)) -o \"$model_stage/models/\(file.path)\""))
        }
        XCTAssertTrue(script.contains("printf '%s\\n' " + HarnessPlugins.offlineEnvironment.map(GuestScripts.shellQuote).joined(separator: " ")))
        XCTAssertTrue(modelScript.contains(#"chown -R hindsight "$model_stage/models" "$model_stage/flashrank""#))
    }

    func testBackgroundProgressCountsPackagesAndModels() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("harness-models-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let harness = try Harness(paths: HarnessPaths(root: root), secrets: SecretStore(service: "org.telegram.agent-harness.tests.\(getpid())"))
        harness.handlesSignals = false
        let memory = try XCTUnwrap(harness.resolvedPlugin(id: HarnessPlugins.memoryId))
        harness.beginBackgroundInstalls([memory])
        XCTAssertEqual(harness.backgroundInstalls.first?.total, HarnessPlugins.hindsightPackageBytes + MemoryModels.totalBytes)
        harness.handleBackgroundInstall("plugin memory: \(PluginInstallProgress.marker) stage=pip bytes=300000000 total=\(HarnessPlugins.hindsightPackageBytes)", plugins: [memory])
        harness.memoryModelsChanged(.downloading(bytes: 100_000_000, total: MemoryModels.totalBytes))
        XCTAssertEqual(harness.backgroundInstalls.first?.bytes, 400_000_000)
        harness.handleBackgroundInstall("plugin memory: downloading the search models", plugins: [memory])
        XCTAssertEqual(harness.backgroundInstalls.first?.packageBytes, HarnessPlugins.hindsightPackageBytes)
        harness.handleBackgroundInstall("plugin memory: failed: the search models couldn't be downloaded from Telegram or huggingface.co: no data for too long", plugins: [memory])
        let failed = try XCTUnwrap(harness.backgroundInstalls.first)
        XCTAssertFalse(failed.isActive, "the failure stays on Home with its reason")
        XCTAssertEqual(CoreL10n.diagnostic(try XCTUnwrap(failed.failure), language: "ru"), "поисковые модели не удалось скачать ни через Telegram, ни с huggingface.co: слишком долго нет данных")
        XCTAssertTrue(harness.pluginFailureSkips(HarnessPlugins.signature(memory)))
        harness.memoryModels.sources = { _ in [] }
        harness.retryBackgroundInstalls()
        XCTAssertTrue(harness.backgroundInstalls.isEmpty)
        XCTAssertFalse(harness.pluginFailureSkips(HarnessPlugins.signature(memory)), "Try Again clears the wait before the next attempt")
    }
}
