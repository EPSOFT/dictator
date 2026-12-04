import CryptoKit
import Foundation

public struct TelegramAssetProgress: Equatable {
    public enum State: String {
        case downloading
        case ready
        case failed
    }

    public var name: String
    public var fingerprint: String?
    public var state: State
    public var bytes: Int64
    public var total: Int64
    public var error: String?

    public init(name: String, fingerprint: String? = nil, state: State, bytes: Int64 = 0, total: Int64 = 0, error: String? = nil) {
        self.name = name
        self.fingerprint = fingerprint
        self.state = state
        self.bytes = bytes
        self.total = total
        self.error = error
    }

    public init?(_ object: [String: Any]) {
        guard let name = object["name"] as? String, TelegramAssets.isName(name), let state = (object["state"] as? String).flatMap(State.init(rawValue:)) else {
            return nil
        }
        let fingerprint = (object["fingerprint"] as? String).flatMap { TelegramAssets.isFingerprint($0) ? $0 : nil }
        let bytes = max((object["bytes"] as? NSNumber)?.int64Value ?? 0, 0)
        let total = max((object["total"] as? NSNumber)?.int64Value ?? 0, 0)
        self.init(name: name, fingerprint: fingerprint, state: state, bytes: bytes, total: total, error: (object["error"] as? String).map { String($0.prefix(300)) })
    }
}

public final class TelegramAssets {
    public static let fetchEvent = "assets.fetch"
    public static let folderName = "telegram-assets"

    private let lock = NSLock()
    private var latest: [String: TelegramAssetProgress] = [:]
    private var listeners: [String: (TelegramAssetProgress) -> Void] = [:]
    var poll: TimeInterval = 0.5

    public init() {
    }

    static func isName(_ value: String) -> Bool {
        return !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }

    static func isFingerprint(_ value: String) -> Bool {
        return value.utf8.count == 16 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    public static func fingerprint(_ files: [(path: String, bytes: Int64, sha256: String)]) -> String {
        let lines = files.map { "\($0.path)\t\($0.bytes)\t\($0.sha256)" }.sorted().joined(separator: "\n")
        return SHA256.hash(data: Data(lines.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public static func sharedFolder(_ paths: HarnessPaths) -> URL? {
        #if DEBUG
        if let override = ProcessInfo.processInfo.environment["AGENT_HARNESS_SHARED_ASSETS"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #endif
        if paths.isStandardRoot {
            return HarnessPaths.sandboxedTelegramFolder()?.appendingPathComponent("assets", isDirectory: true)
        }
        return paths.root.appendingPathComponent(folderName, isDirectory: true)
    }

    static func telegramPresent(_ paths: HarnessPaths) -> Bool {
        if paths.isStandardRoot {
            return HarnessPaths.sandboxedTelegramFolder() != nil
        }
        return sharedFolder(paths).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    public static func folder(_ base: URL?, name: String, fingerprint: String) -> URL? {
        guard isName(name), isFingerprint(fingerprint) else {
            return nil
        }
        return base?.appendingPathComponent(name, isDirectory: true).appendingPathComponent(fingerprint, isDirectory: true)
    }

    public static func archiveName(name: String, fingerprint: String) -> String {
        return "dictator-\(name)-\(fingerprint).tar"
    }

    public static func archive(_ base: URL?, name: String, fingerprint: String) -> URL? {
        return folder(base, name: name, fingerprint: fingerprint)?.appendingPathComponent(archiveName(name: name, fingerprint: fingerprint))
    }

    static func regularFileSize(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber else {
            return nil
        }
        return size.int64Value
    }

    static func readChunks(_ handle: FileHandle, size: Int, _ body: (Data) -> Bool) throws {
        var more = true
        var failure: Error?
        while more {
            autoreleasepool {
                do {
                    guard let chunk = try handle.read(upToCount: size), !chunk.isEmpty else {
                        more = false
                        return
                    }
                    more = body(chunk)
                } catch {
                    failure = error
                    more = false
                }
            }
        }
        if let failure {
            throw failure
        }
    }

    public static func request(name: String, fingerprint: String, build: Int) -> [String: Any] {
        return ["name": name, "fingerprint": fingerprint, "build": build]
    }

    public static var currentBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    public func listen(_ name: String, _ handler: @escaping (TelegramAssetProgress) -> Void) {
        lock.lock()
        listeners[name] = handler
        lock.unlock()
    }

    public func forget(_ name: String) {
        lock.lock()
        latest[name] = nil
        lock.unlock()
    }

    func current(_ name: String) -> TelegramAssetProgress? {
        lock.lock()
        defer { lock.unlock() }
        return latest[name]
    }

    @discardableResult
    public func progress(_ object: [String: Any]) -> Bool {
        guard let progress = TelegramAssetProgress(object) else {
            return false
        }
        lock.lock()
        latest[progress.name] = progress
        let handler = listeners[progress.name]
        lock.unlock()
        handler?(progress)
        return true
    }

    public enum Outcome: Equatable {
        case ready
        case failed(String)
    }

    public func wait(name: String, fingerprint: String, stall: TimeInterval, stopped: () -> Bool = { false }, progress: (Int64, Int64) -> Void) -> Outcome {
        var lastBytes: Int64 = -1
        var lastChange = ProcessInfo.processInfo.systemUptime
        while true {
            Thread.sleep(forTimeInterval: poll)
            if stopped() {
                return .failed("stopped")
            }
            let now = ProcessInfo.processInfo.systemUptime
            guard let update = current(name), update.fingerprint.map({ $0 == fingerprint }) != false else {
                if now - lastChange > stall {
                    return .failed("Telegram didn't start the download")
                }
                continue
            }
            switch update.state {
            case .downloading:
                if update.bytes != lastBytes {
                    lastBytes = update.bytes
                    lastChange = now
                    progress(update.bytes, update.total)
                } else if now - lastChange > stall {
                    return .failed("Telegram's download stalled at \(max(lastBytes, 0)) bytes")
                }
            case .failed:
                return .failed(update.error ?? "no reason")
            case .ready:
                return .ready
            }
        }
    }

    public static func extract(_ archive: URL, members: [String], into folder: URL, timeout: TimeInterval = 600, onFailure: (String) -> Void = { _ in }) -> Bool {
        guard !members.isEmpty, members.allSatisfy(isMember) else {
            onFailure("invalid archive member list")
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-x", "--no-same-owner", "--no-same-permissions", "-f", archive.path, "-C", folder.path, "--"] + members
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        do {
            try process.run()
        } catch {
            onFailure(HarnessMessage.diagnostic(error))
            return false
        }
        let limit = DispatchWorkItem { [weak process] in
            if process?.isRunning == true {
                process?.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: limit)
        let detail = diagnosticOutput(errors)
        process.waitUntilExit()
        limit.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            onFailure("tar exited with status \(process.terminationStatus). \(detail)")
            return false
        }
        return true
    }

    static func diagnosticOutput(_ errors: Pipe) -> String {
        var output = Data()
        try? readChunks(errors.fileHandleForReading, size: 4096) { bytes in
            output.append(bytes.prefix(2048 - output.count))
            return true
        }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isMember(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && path.utf8.count <= 200 && !path.hasPrefix("/") && parts.allSatisfy { part in
            !part.isEmpty && part != "." && part != ".." && part.utf8.allSatisfy { (97...122).contains($0) || (65...90).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 || $0 == 46 }
        }
    }
}
