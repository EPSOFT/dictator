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
        XCTAssertTrue(script.contains("ASSET = \"\(MemoryModels.assetName)\""))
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

    func testFilesTelegramAlreadyDownloadedAreTakenFirst() throws {
        let content = Data("weights from the updates channel".utf8)
        let shared = root.appendingPathComponent("group/assets/memory-models", isDirectory: true)
        try FileManager.default.createDirectory(at: shared.appendingPathComponent("emb"), withIntermediateDirectories: true)
        try content.write(to: shared.appendingPathComponent("emb/model.onnx"))
        try Data("tampered".utf8).write(to: shared.appendingPathComponent("emb/other.bin"))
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
            XCTAssertTrue(script.contains("/harness/models/files/\(file.path) -o \(HarnessPlugins.modelRoot)/\(file.path).part"), file.path)
            XCTAssertTrue(script.contains("echo \"\(file.sha256)  \(HarnessPlugins.modelRoot)/\(file.path).part\" | sha256sum -c --status"), file.path)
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
