import CryptoKit
import Foundation

struct GoldenImage {
    static let updates = URL(string: "https://osx.telegram.org/updates/")!
    static let filename = "dictator-arm64.raw.zst"
    static let manifestName = "manifest.json"
    let paths: HarnessPaths
    let journal: Journal
    let build: String
    let remote: URL
    let decoder: URL
    var catalogURL: URL?
    var trustsRemoteCatalog: Bool
    var fetchFromTelegram: (_ name: String, _ fingerprint: String, _ progress: @escaping (Int64, Int64) -> Void) -> TelegramAssets.Outcome = { _, _, _ in .failed("Telegram isn't connected") }
    var progress: (Int64, Int64) -> Void = { _, _ in }
    enum Stage {
        case downloading, verifying, unpacking(Double)
    }

    var curlTool = URL(fileURLWithPath: "/usr/bin/curl")
    var stage: (Stage) -> Void = { _ in }
    var stallTimeout: TimeInterval = 30

    static var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    static func feed(build: String, beta: Bool) -> URL {
        let directory = beta ? updates.appendingPathComponent("beta") : updates
        return directory.appendingPathComponent("dictator-golden/\(build)/\(manifestName)")
    }

    init(paths: HarnessPaths, journal: Journal, build: String = Self.currentBuild, manifest: URL? = nil, decoder: URL? = nil) {
        self.paths = paths
        self.journal = journal
        self.build = build
        let beta = Bundle.main.object(forInfoDictionaryKey: "DictatorGoldenChannel") as? String == "beta"
        var source = manifest ?? Self.feed(build: build, beta: beta)
        var trusted = manifest != nil
        #if DEBUG
        if manifest == nil, !paths.isStandardRoot, let value = ProcessInfo.processInfo.environment["DICTATOR_GOLDEN_MANIFEST"], let url = URL(string: value), url.isFileURL || (url.scheme == "https" && url.host == "127.0.0.1") {
            source = url
            trusted = true
        }
        #endif
        self.catalogURL = manifest == nil ? Bundle.main.url(forResource: "golden-layers", withExtension: "json") : nil
        self.trustsRemoteCatalog = trusted
        self.remote = source
        self.decoder = decoder ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/dictator-unzstd")
    }

    var cache: URL { paths.cache.appendingPathComponent("dictator-golden/\(build)", isDirectory: true) }

    static func size(_ url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular, let bytes = attributes[.size] as? NSNumber else {
            throw HarnessFailure("Expected a regular file at \(url.lastPathComponent)")
        }
        return bytes.int64Value
    }

    static func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        try TelegramAssets.readChunks(file, size: 4 << 20) { bytes in
            hash.update(data: bytes)
            return true
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func read<T: Decodable>(_ type: T.Type, from file: URL) throws -> T {
        guard try size(file) <= 128 * 1024 else { throw HarnessFailure("Golden manifest is too large") }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 128 * 1024 + 1) ?? Data()
        guard data.count <= 128 * 1024 else { throw HarnessFailure("Golden manifest is too large") }
        return try JSONDecoder().decode(type, from: data)
    }

    static func process(_ tool: URL, _ arguments: [String], errors: Pipe? = nil) throws -> Process {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        if let errors { process.standardError = errors }
        try process.run()
        return process
    }

    private func curl(_ url: URL, to file: URL, options: [String]) throws -> Process {
        guard url.scheme == "https" else { throw HarnessFailure("Expected an HTTPS golden image URL") }
        return try Self.process(curlTool, ["-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "10", "--output", file.path] + options + [url.absoluteString])
    }

    private func catalog(_ source: URL) throws -> GoldenCatalog {
        let manager = FileManager.default
        try manager.createEnterableDirectory(at: cache)
        func load(_ file: URL) throws -> GoldenCatalog {
            let catalog = try Self.read(GoldenCatalog.self, from: file)
            guard catalog.build == build else { throw HarnessFailure("Wrong golden catalog build") }
            return catalog
        }
        if source.isFileURL { return try load(source) }
        let saved = cache.appendingPathComponent(Self.manifestName)
        if let local = try? load(saved) { return local }
        let temporary = cache.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: temporary) }
        let task = try curl(source, to: temporary, options: ["--max-time", "12", "--max-filesize", "131072"])
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw HarnessFailure("Golden catalog unavailable for build \(build)") }
        let result = try load(temporary)
        try Harness.replace(saved, with: temporary)
        return result
    }

    var sharedAssets: URL? { TelegramAssets.sharedFolder(paths) }

    func trustedCatalog() throws -> GoldenCatalog {
        if let catalogURL { return try catalog(catalogURL) }
        guard trustsRemoteCatalog else { throw HarnessFailure("This Dictator build carries no golden catalog") }
        return try catalog(remote)
    }

    func asset(_ name: String, base: String? = nil) throws -> (GoldenLayer, URL) {
        guard let layer = try trustedCatalog().layers[name] else { throw HarnessFailure("No release asset for \(name)") }
        try layer.validate(name: name, base: base)
        let manager = FileManager.default
        let folder = paths.cache.appendingPathComponent("assets/" + layer.directory)
        try manager.createEnterableDirectory(at: folder)
        let archive = folder.appendingPathComponent(layer.archive.name)
        func verified(_ file: URL) -> Bool {
            (try? Self.size(file)) == layer.archive.bytes && (try? Self.digest(file)) == layer.archive.sha256
        }
        if verified(archive) { return (layer, archive) }
        func importArchive(_ source: URL) -> Bool {
            let temporary = archive.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            defer { try? manager.removeItem(at: temporary) }
            do {
                guard TelegramAssets.regularFileSize(source) == layer.archive.bytes else { return false }
                try manager.copyItem(at: source, to: temporary)
                guard verified(temporary) else { return false }
                try Harness.replace(archive, with: temporary)
                return true
            } catch { return false }
        }
        func sharedArchive() -> URL? {
            guard let file = TelegramAssets.archive(sharedAssets, name: layer.name, fingerprint: layer.fingerprint),
                  file.lastPathComponent == layer.archive.name,
                  TelegramAssets.regularFileSize(file) == layer.archive.bytes else { return nil }
            return file
        }
        if let shared = sharedArchive() {
            if importArchive(shared) {
                journal.log("golden", "took \(name) \(layer.fingerprint) that Telegram downloaded")
                return (layer, archive)
            }
            journal.log("golden", "Telegram's copy of \(name) \(layer.fingerprint) doesn't match this build's catalog")
        }
        switch fetchFromTelegram(name, layer.fingerprint, { received, total in progress(received, total) }) {
        case .ready:
            if let shared = sharedArchive(), importArchive(shared) {
                journal.log("golden", "took \(name) \(layer.fingerprint) from Telegram's updates channel")
                return (layer, archive)
            }
            journal.log("golden", "Telegram's copy of \(name) \(layer.fingerprint) is missing or doesn't match this build's catalog")
        case let .failed(reason):
            journal.log("golden", "Telegram couldn't fetch \(name) \(layer.fingerprint): \(reason)")
        }
        let source = remote.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(layer.directory)
        if remote.isFileURL {
            guard importArchive(source.appendingPathComponent(layer.archive.name)) else { throw HarnessFailure("Missing or invalid \(name) asset") }
        } else {
            journal.log("golden", "downloading \(name) \(layer.fingerprint) over HTTPS")
            let partial = folder.appendingPathComponent(layer.archive.sha256 + ".part")
            try download(source.appendingPathComponent(layer.archive.name), to: partial, bytes: layer.archive.bytes)
            guard verified(partial) else {
                try? manager.removeItem(at: partial)
                throw HarnessFailure("Invalid \(name) SHA-256")
            }
            try Harness.replace(archive, with: partial)
        }
        return (layer, archive)
    }

    func download(_ url: URL, to partial: URL, bytes: Int64) throws {
        for attempt in 1...2 {
            var previous = (try? Self.size(partial)) ?? 0
            if previous == bytes { return }
            if previous > bytes {
                try FileManager.default.removeItem(at: partial)
                previous = 0
            }
            progress(previous, bytes)
            let task = try curl(url, to: partial, options: ["--continue-at", "-", "--max-filesize", String(bytes)])
            var changed = ProcessInfo.processInfo.systemUptime
            while task.isRunning {
                Thread.sleep(forTimeInterval: 0.25)
                let size = (try? Self.size(partial)) ?? 0
                let now = ProcessInfo.processInfo.systemUptime
                if size != previous {
                    changed = now
                    previous = size
                    progress(min(size, bytes), bytes)
                }
                if size > bytes || now - changed >= stallTimeout {
                    if task.isRunning { task.terminate() }
                    break
                }
            }
            task.waitUntilExit()
            if task.terminationStatus == 0, (try? Self.size(partial)) == bytes {
                progress(bytes, bytes)
                return
            }
            if task.terminationStatus == 33 || task.terminationStatus == 22 || previous >= bytes {
                try? FileManager.default.removeItem(at: partial)
            }
            if attempt == 1 { journal.log("golden", "download interrupted at \(previous) bytes (curl \(task.terminationStatus)); retrying") }
        }
        throw HarnessFailure("Golden image download failed after two attempts")
    }

    func prepare(sizeGB: UInt64) throws -> String {
        let manager = FileManager.default
        guard manager.isExecutableFile(atPath: decoder.path) else { throw HarnessFailure("Golden image decoder is missing") }
        stage(.downloading)
        let (layer, archive) = try asset("golden-base")
        guard let rawBytes = layer.rawBytes else { throw HarnessFailure("Missing raw disk size") }
        let volume = VMStorage.Volume.inspect(paths.vm)
        let diskBytes = max(rawBytes, try VMStorage.diskBytes(sizeGB))
        let problem = volume.sparse ? volume.problem(largestFile: diskBytes, requiredFree: 0) : volume.setupProblem(diskBytes: diskBytes)
        if let problem {
            throw HarnessFailure(CoreL10n.Message(english: VMStorage.message(problem, language: "en"), localized: VMStorage.message(problem)))
        }
        progress(layer.archive.bytes, layer.archive.bytes)
        stage(.verifying)
        stage(.unpacking(0))
        let output = paths.vm.appendingPathComponent("golden-working.raw.partial")
        if manager.fileExists(atPath: output.path) { try manager.removeItem(at: output) }
        defer { try? manager.removeItem(at: output) }
        let script = #"set -o pipefail; ulimit -f "$1" && /usr/bin/tar -xOf "$4" dictator-arm64.raw.zst | "$2" -q -d --long=27 --sparse -o "$3""#
        let errors = Pipe()
        let task = try Self.process(URL(fileURLWithPath: "/bin/bash"), ["-c", script, "golden", String((rawBytes + 1023) / 1024), decoder.path, output.path, archive.path], errors: errors)
        let monitor = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: monitor) {
            while task.isRunning {
                let written = (try? Self.size(output)) ?? 0
                stage(.unpacking(min(1, Double(written) / Double(rawBytes))))
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        let detail = TelegramAssets.diagnosticOutput(errors)
        task.waitUntilExit()
        monitor.wait()
        let actual = TelegramAssets.regularFileSize(output)
        guard task.terminationStatus == 0, actual == rawBytes else {
            let size = VMStorage.sizeMessage(output, expected: rawBytes, actual: actual, format: volume.name)
            if task.terminationStatus != 0 {
                let failure = HarnessFailure(CoreL10n.message("vmStorage.decoderFailed", archive.lastPathComponent, volume.name as Any? ?? CoreL10n.message("common.status.unknown"), task.terminationStatus))
                journal.log("golden", "\(failure.message) \(size.english) \(detail)")
                throw failure
            }
            throw HarnessFailure(size)
        }
        if diskBytes > rawBytes {
            do {
                let file = try FileHandle(forWritingTo: output)
                defer { try? file.close() }
                try file.truncate(atOffset: UInt64(diskBytes))
            } catch {
                let size = VMStorage.sizeMessage(output, expected: diskBytes, actual: TelegramAssets.regularFileSize(output), format: volume.name)
                journal.log("golden", "\(size.english) \(HarnessMessage.diagnostic(error))")
                throw error
            }
        }
        try Harness.replace(paths.disk, with: output)
        journal.log("golden", "verified golden-base \(layer.fingerprint)")
        return layer.fingerprint
    }
}

extension SetupProgress {
    public static var goldenMinutes: Int {
        var estimate = SetupProgress(background: HarnessPlugins.defaults)
        estimate.beginGolden()
        return Int(ceil(estimate.remaining() / 60))
    }

    public var visibleSteps: [Item] {
        self[.download].goldenTitle == nil ? items : items.filter { $0.state != .skipped }
    }

    mutating func beginGolden() {
        self[.download].goldenTitle = CoreL10n.tr("golden.download")
        self[.unpack].goldenTitle = CoreL10n.tr("golden.unpack")
        self[.boot].goldenTitle = CoreL10n.tr("golden.boot")
        for step in [Step.agent, .warmup] { skip(step, CoreL10n.tr("golden.included")) }
        skip(.tools, CoreL10n.tr("setupProgress.installs.after.the.agent.starts"))
        begin(.download)
    }
}
