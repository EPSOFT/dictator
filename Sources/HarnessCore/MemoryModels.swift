import CryptoKit
import Foundation

public struct MemoryModelFile: Equatable {
    public let model: String
    public let name: String
    public let bytes: Int64
    public let sha256: String
    public let upstream: String

    public var path: String { "\(model)/\(name)" }
}

public enum MemoryModels {
    public static let assetName = "memory-models"
    public static let embedding = "multilingual-e5-small"
    public static let reranker = "ms-marco-MultiBERT-L-12"
    static let embeddingUpstream = "https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/onnx/"
    static let rerankerUpstream = "https://huggingface.co/prithivida/flashrank/resolve/858a1ac046a05663a35367eac852d7f76feeefdd/"
    public static let embeddingFile = "model_qint8_avx512_vnni.onnx"
    public static let rerankerArchive = "ms-marco-MultiBERT-L-12.zip"

    public static let files: [MemoryModelFile] = [
        MemoryModelFile(model: embedding, name: embeddingFile, bytes: 118_346_824, sha256: "dd476dd0c2514e9b9be83aeb3853fac0763e0bdf4a71645407587d77c48a2d88", upstream: embeddingUpstream + embeddingFile),
        MemoryModelFile(model: embedding, name: "tokenizer.json", bytes: 17_082_730, sha256: "0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39", upstream: embeddingUpstream + "tokenizer.json"),
        MemoryModelFile(model: embedding, name: "sentencepiece.bpe.model", bytes: 5_069_051, sha256: "cfc8146abe2a0488e9e2a0c56de7952f7c11ab059eca145a0a727afce0db2865", upstream: embeddingUpstream + "sentencepiece.bpe.model"),
        MemoryModelFile(model: embedding, name: "tokenizer_config.json", bytes: 443, sha256: "a1d6bc8734a6f635dc158508bef000f8e2e5a759c7d92f984b2c86e5ff53425b", upstream: embeddingUpstream + "tokenizer_config.json"),
        MemoryModelFile(model: embedding, name: "special_tokens_map.json", bytes: 167, sha256: "d05497f1da52c5e09554c0cd874037a083e1dc1b9cfd48034d1c717f1afc07a7", upstream: embeddingUpstream + "special_tokens_map.json"),
        MemoryModelFile(model: embedding, name: "config.json", bytes: 653, sha256: "bbb7c1333fc4b3e27fbc9cd5d2070aabcc1d4dfb99917c3633e772f97545a6b6", upstream: embeddingUpstream + "config.json"),
        MemoryModelFile(model: reranker, name: rerankerArchive, bytes: 103_473_926, sha256: "2c8ae5542f1538e355e9f295d349fc030b5cf7d398c8728c362f0e5129776971", upstream: rerankerUpstream + rerankerArchive)
    ]

    public static var totalBytes: Int64 {
        files.reduce(0) { $0 + $1.bytes }
    }

    static func file(path: String) -> MemoryModelFile? {
        files.first { $0.path == path }
    }

    static var sourceOverride: [String]? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["AGENT_HARNESS_MODEL_SOURCES"].map { $0.split(separator: ",").map(String.init) }
        #else
        return nil
        #endif
    }

    static func sources(_ file: MemoryModelFile, override: [String]? = sourceOverride) -> [URL] {
        if let override {
            return override.compactMap { URL(string: "\($0)/\(file.path)") }
        }
        return [URL(string: file.upstream)].compactMap { $0 }
    }

    public static var fingerprint: String {
        TelegramAssets.fingerprint(files.map { (path: $0.path, bytes: $0.bytes, sha256: $0.sha256) })
    }

    public static func manifest() -> [String: Any] {
        return ["name": assetName, "fingerprint": fingerprint, "files": files.map { ["path": $0.path, "bytes": $0.bytes, "sha256": $0.sha256, "upstream": $0.upstream] }, "totalBytes": totalBytes]
    }
}

public final class MemoryModelStore {
    public enum State: Equatable {
        case idle
        case downloading(bytes: Int64, total: Int64)
        case ready
        case failed(String)

        public var guestStatus: String {
            switch self {
            case .idle: return "waiting"
            case let .downloading(bytes, total): return "downloading \(bytes) \(total)"
            case .ready: return "ready"
            case let .failed(reason): return "failed \(reason)"
            }
        }
    }

    public let directory: URL
    public let shared: URL?
    private let journal: Journal
    private let lock = NSLock()
    private var stateValue: State = .idle
    private var running = false
    private var storageChanging = false
    var sources: (MemoryModelFile) -> [URL] = { MemoryModels.sources($0) }
    var files = MemoryModels.files
    var stallTimeout: TimeInterval = 30
    public var fetchFromTelegram: ((_ progress: @escaping (Int64, Int64) -> Void) -> TelegramAssets.Outcome)?
    var attemptsWithProgress = 4
    var makeSession: (URLSessionConfiguration, URLSessionDelegate) -> URLSession = { URLSession(configuration: $0, delegate: $1, delegateQueue: nil) }
    public var onChange: ((State) -> Void)?

    public init(directory: URL, shared: URL? = nil, journal: Journal) {
        self.directory = directory
        self.shared = shared
        self.journal = journal
    }

    public var state: State {
        lock.lock()
        defer { lock.unlock() }
        return stateValue
    }

    func beginStorageChange() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !running, !storageChanging else { return false }
        storageChanging = true
        return true
    }

    func endStorageChange() {
        lock.lock()
        storageChanging = false
        lock.unlock()
    }

    public func start() {
        lock.lock()
        if running || storageChanging || stateValue == .ready {
            lock.unlock()
            return
        }
        running = true
        lock.unlock()
        Thread.detachNewThread { [weak self] in
            self?.run()
        }
    }

    func fromTelegram(_ missing: [MemoryModelFile], done: Int64, total: Int64) -> [MemoryModelFile] {
        guard let fetch = fetchFromTelegram else {
            return missing
        }
        journal.log("memory", "asking Telegram for the search models")
        let missingBytes = missing.reduce(0) { $0 + $1.bytes }
        let outcome = fetch { [weak self] bytes, size in
            let fraction = size > 0 ? Double(bytes) / Double(size) : 0
            self?.set(.downloading(bytes: done + Int64(Double(missingBytes) * min(max(fraction, 0), 1)), total: total))
        }
        if case let .failed(reason) = outcome {
            journal.log("memory", "Telegram couldn't fetch the search models (\(reason)); downloading them from huggingface.co")
            return missing
        }
        let left = adoptShared(missing)
        journal.log("memory", left.isEmpty ? "took the search models Telegram fetched from its updates channel" : "downloading the remaining \(left.count) search model files from huggingface.co")
        return left
    }

    func adoptShared(_ missing: [MemoryModelFile]) -> [MemoryModelFile] {
        guard !missing.isEmpty, let shared, let archive = TelegramAssets.archive(shared.deletingLastPathComponent().deletingLastPathComponent(), name: MemoryModels.assetName, fingerprint: shared.lastPathComponent),
              let size = TelegramAssets.regularFileSize(archive), size > 0 else {
            return missing
        }
        let manager = FileManager.default
        let staging = directory.appendingPathComponent(".telegram-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        let volume = VMStorage.Volume.inspect(directory)
        func report(_ reason: String) {
            journal.log("memory", "unpacking \(archive.lastPathComponent) into \(directory.path) on \(volume.name ?? "unknown") failed. \(reason)")
        }
        let required = missing.reduce(0) { $0 + $1.bytes }
        if let free = volume.freeBytes, free < required {
            report("the archive members need \(required) bytes and the volume has \(free) bytes free")
            return missing
        }
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch {
            report(HarnessMessage.diagnostic(error))
            return missing
        }
        let members = missing.map { "\(MemoryModels.assetName)/\($0.path)" }
        var diagnostics = [String]()
        let extracted = TelegramAssets.extract(archive, members: members, into: staging) { diagnostics.append($0) }
        let unpacked = staging.appendingPathComponent(MemoryModels.assetName, isDirectory: true)
        if let file = missing.first(where: { TelegramAssets.regularFileSize(unpacked.appendingPathComponent($0.path)) != $0.bytes }) {
            let url = unpacked.appendingPathComponent(file.path)
            diagnostics.append(VMStorage.sizeMessage(url, expected: file.bytes, actual: TelegramAssets.regularFileSize(url), format: volume.name).english)
        }
        if !diagnostics.isEmpty { report(diagnostics.joined(separator: " ")) }
        guard extracted else { return missing }
        return missing.filter { !adopt($0, from: unpacked.appendingPathComponent($0.path)) }
    }

    public func url(for path: String) -> URL? {
        guard state == .ready, let file = files.first(where: { $0.path == path }) else {
            return nil
        }
        return location(file)
    }

    func adopt(_ file: MemoryModelFile, from source: URL) -> Bool {
        guard MemoryModelStore.verified(source, file) else {
            return false
        }
        let target = location(file)
        let staged = target.appendingPathExtension("part")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: staged) }
        do {
            try manager.createEnterableDirectory(at: target.deletingLastPathComponent())
            if manager.fileExists(atPath: staged.path) { try manager.removeItem(at: staged) }
            try manager.copyItem(at: source, to: staged)
            guard MemoryModelStore.verified(staged, file) else {
                let size = VMStorage.sizeMessage(staged, expected: file.bytes, actual: TelegramAssets.regularFileSize(staged), format: VMStorage.Volume.inspect(directory).name)
                journal.log("memory", "verification failed for \(file.path). \(size.english)")
                return false
            }
            try Harness.replace(target, with: staged)
            return true
        } catch {
            journal.log("memory", "storing \(file.path) on \(VMStorage.Volume.inspect(directory).name ?? "unknown") failed. \(HarnessMessage.diagnostic(error))")
            return false
        }
    }

    func location(_ file: MemoryModelFile) -> URL {
        directory.appendingPathComponent(file.model, isDirectory: true).appendingPathComponent(file.name)
    }

    private func set(_ next: State) {
        lock.lock()
        stateValue = next
        if next == .ready || next.isFailure {
            running = false
        }
        lock.unlock()
        onChange?(next)
    }

    func run() {
        let total = files.reduce(0) { $0 + $1.bytes }
        var done: Int64 = 0
        var missing: [MemoryModelFile] = []
        for file in files {
            if MemoryModelStore.verified(location(file), file) {
                done += file.bytes
            } else {
                missing.append(file)
            }
        }
        let fromShared = adoptShared(missing)
        if fromShared.count < missing.count {
            journal.log("memory", "took \(missing.count - fromShared.count) search model files that Telegram downloaded")
            done += missing.filter { !fromShared.contains($0) }.reduce(0) { $0 + $1.bytes }
            missing = fromShared
        }
        if !missing.isEmpty {
            set(.downloading(bytes: done, total: total))
            missing = fromTelegram(missing, done: done, total: total)
            done = total - missing.reduce(0) { $0 + $1.bytes }
        }
        guard !missing.isEmpty else {
            journal.log("memory", "the search models are on this Mac")
            set(.ready)
            return
        }
        set(.downloading(bytes: done, total: total))
        journal.log("memory", "downloading the search models (\(missing.count) files, \(ByteCountFormatter.string(fromByteCount: missing.reduce(0) { $0 + $1.bytes }, countStyle: .file)))")
        let started = Date()
        for file in missing {
            let before = done
            let result = fetch(file) { [weak self] received in
                self?.set(.downloading(bytes: before + min(received, file.bytes), total: total))
            }
            switch result {
            case .success:
                done = before + file.bytes
                set(.downloading(bytes: done, total: total))
            case let .failure(reason):
                set(.failed(MemoryModelStore.failure(reason)))
                return
            }
        }
        journal.log("memory", "the search models are ready after \(Int(Date().timeIntervalSince(started))) s")
        set(.ready)
    }

    enum Fetch: Equatable {
        case success
        case failure(String)
    }

    static func failure(_ reason: String) -> String {
        return "the search models couldn't be downloaded from Telegram or huggingface.co: \(reason.isEmpty ? "no answer" : reason)"
    }

    func fetch(_ file: MemoryModelFile, progress: @escaping (Int64) -> Void) -> Fetch {
        let target = location(file)
        try? FileManager.default.createEnterableDirectory(at: target.deletingLastPathComponent())
        var problem = ""
        for source in sources(file) {
            let host = source.host ?? source.absoluteString
            var resume: Data?
            var attempt = 0
            while true {
                attempt += 1
                let outcome = download(source, to: target, resume: resume, progress: progress)
                switch outcome {
                case .finished:
                    if MemoryModelStore.verified(target, file) {
                        journal.log("memory", "\(file.path) from \(host) verified")
                        return .success
                    }
                    try? FileManager.default.removeItem(at: target)
                    problem = "the file didn't match its checksum"
                case let .interrupted(error, data, received):
                    if received > 0, let data, attempt < attemptsWithProgress {
                        journal.log("memory", "\(file.path) from \(host) stopped after \(received) bytes (\(error)); resuming")
                        resume = data
                        continue
                    }
                    problem = error
                }
                break
            }
            journal.log("memory", "\(file.path) from \(host): \(problem)")
        }
        return .failure(problem)
    }

    enum Download {
        case finished
        case interrupted(String, Data?, Int64)
    }

    func download(_ url: URL, to target: URL, resume: Data?, progress: @escaping (Int64) -> Void) -> Download {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = stallTimeout
        configuration.timeoutIntervalForResource = 3 * 3600
        configuration.waitsForConnectivity = false
        let done = DispatchSemaphore(value: 0)
        var outcome = Download.interrupted("no answer", nil, 0)
        let delegate = ModelDownloadDelegate(progress: progress) { location, status, error, data, received in
            if let location, (200 ... 299).contains(status) {
                try? FileManager.default.removeItem(at: target)
                do {
                    try FileManager.default.moveItem(at: location, to: target)
                    outcome = .finished
                } catch {
                    outcome = .interrupted("\(error.localizedDescription)", nil, received)
                }
            } else if location != nil {
                outcome = .interrupted("HTTP \(status)", nil, 0)
            } else {
                outcome = .interrupted(MemoryModelStore.describe(error), data, received)
            }
            done.signal()
        }
        let session = makeSession(configuration, delegate)
        if let resume {
            session.downloadTask(withResumeData: resume).resume()
        } else {
            session.downloadTask(with: url).resume()
        }
        done.wait()
        session.finishTasksAndInvalidate()
        return outcome
    }

    static func describe(_ error: Error?) -> String {
        guard let error = error as NSError? else {
            return "no answer"
        }
        guard error.domain == NSURLErrorDomain else {
            return error.localizedDescription
        }
        switch error.code {
        case NSURLErrorTimedOut: return "no data for too long"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: return "the name didn't resolve"
        case NSURLErrorCannotConnectToHost: return "the connection was refused"
        case NSURLErrorNotConnectedToInternet: return "this Mac is offline"
        case NSURLErrorNetworkConnectionLost: return "the connection dropped"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateNotYetValid, NSURLErrorServerCertificateHasUnknownRoot: return "the secure connection failed"
        default: return error.localizedDescription
        }
    }

    static func verified(_ url: URL, _ file: MemoryModelFile) -> Bool {
        guard TelegramAssets.regularFileSize(url) == file.bytes, let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        guard (try? TelegramAssets.readChunks(handle, size: 4 * 1024 * 1024, { chunk in
            hasher.update(data: chunk)
            return true
        })) != nil else {
            return false
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
    }
}

extension MemoryModelStore.State {
    var isFailure: Bool {
        if case .failed = self {
            return true
        }
        return false
    }
}

private final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let progress: (Int64) -> Void
    private let completion: (URL?, Int, Error?, Data?, Int64) -> Void
    private var received: Int64 = 0
    private var finished = false
    private var lastReport = Date.distantPast

    init(progress: @escaping (Int64) -> Void, completion: @escaping (URL?, Int, Error?, Data?, Int64) -> Void) {
        self.progress = progress
        self.completion = completion
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        received = totalBytesWritten
        let now = Date()
        if now.timeIntervalSince(lastReport) >= 0.5 {
            lastReport = now
            progress(totalBytesWritten)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset fileOffset: Int64, expectedTotalBytes: Int64) {
        received = fileOffset
        progress(fileOffset)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        finished = true
        completion(location, (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200, nil, nil, received)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !finished else { return }
        let data = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        completion(nil, (task.response as? HTTPURLResponse)?.statusCode ?? 0, error, data, received)
    }
}
