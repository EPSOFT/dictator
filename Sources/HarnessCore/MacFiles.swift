import Foundation
import UniformTypeIdentifiers

public final class MacFileGate {
    public static let sizeLimit = 40 * 1024 * 1024
    public static let memory: TimeInterval = 6 * 3600
    public static let blockedFolders = ["Library", ".ssh", ".gnupg", ".aws", ".config", ".kube", ".docker", ".netrc", ".git-credentials", ".password-store", ".local/share/keyrings", "Keychains"]

    private let lock = NSLock()
    private let home: String
    private let now: () -> Date
    private var seen: [String: Date] = [:]

    public init(home: String = NSHomeDirectory(), now: @escaping () -> Date = Date.init) {
        self.home = (home as NSString).standardizingPath
        self.now = now
    }

    public func grantHostProduced(_ path: String) {
        let granted = MacFileGate.normalizedResolved(path, home: home)
        guard granted.hasPrefix("/") else { return }
        lock.lock()
        let date = now()
        seen[granted] = date
        seen = seen.filter { date.timeIntervalSince($0.value) < MacFileGate.memory }
        lock.unlock()
    }

    public func isGranted(_ resolvedPath: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let granted = seen[resolvedPath] else { return false }
        return now().timeIntervalSince(granted) < MacFileGate.memory
    }

    static func normalizedResolved(_ path: String, home: String) -> String {
        return URL(fileURLWithPath: normalize(path, home: home)).resolvingSymlinksInPath().path
    }

    static func normalize(_ path: String, home: String) -> String {
        var value = path.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\"'`()[]{}<>,;"))
        if value.hasPrefix("~/") {
            value = home + String(value.dropFirst())
        }
        return (value as NSString).standardizingPath
    }

    public func check(_ path: String) -> Result<URL, HarnessFailure> {
        let normalized = MacFileGate.normalize(path, home: home)
        guard normalized.hasPrefix("/") else {
            return .failure(HarnessFailure("give the full Mac path, e.g. /Users/you/Desktop/file.png"))
        }
        let resolved = URL(fileURLWithPath: normalized).resolvingSymlinksInPath().path
        let allowedRoots = [home, "/tmp", "/private/tmp", "/Volumes"]
        guard allowedRoots.contains(where: { resolved == $0 || resolved.hasPrefix($0 + "/") }) else {
            return .failure(HarnessFailure("only files in the user's home folder, /tmp or external drives can be fetched"))
        }
        if resolved.hasPrefix(home + "/") {
            let relative = String(resolved.dropFirst(home.count + 1))
            if let blocked = MacFileGate.blockedFolders.first(where: { relative == $0 || relative.hasPrefix($0 + "/") }) {
                return .failure(HarnessFailure("~/\(blocked) holds private settings and keys; it can't be fetched"))
            }
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return .failure(HarnessFailure("no file at \(normalized) on the Mac"))
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: resolved)[.size] as? NSNumber)?.intValue ?? 0
        guard size <= MacFileGate.sizeLimit else {
            return .failure(HarnessFailure("files are at most 40 MB"))
        }
        return .success(URL(fileURLWithPath: resolved))
    }

    public static func readWithoutFollowingLinks(_ url: URL) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            return nil
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let data = handle.readData(ofLength: MacFileGate.sizeLimit + 1)
        guard data.count <= MacFileGate.sizeLimit else {
            return nil
        }
        return data
    }

    public static func mimeType(_ url: URL) -> String {
        return UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }
}
