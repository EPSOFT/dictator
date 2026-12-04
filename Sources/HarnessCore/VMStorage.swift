import Darwin
import Foundation

public final class HarnessStorageLocation: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL?

    public init(_ url: URL? = nil) {
        value = url
    }

    public var url: URL? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            value = newValue
            lock.unlock()
        }
    }
}

public enum VMStorage {
    public static let folderName = "Dictator VM"
    public static let folderNames = [folderName, "Teleharness VM"]
    public static let movedDirectories = ["vm", "cache"]
    public static let spareBytes: Int64 = 1 << 30

    struct Volume {
        let format: String?
        let sparse: Bool
        let maximumFileSize: Int64?
        let caseSensitive: Bool
        let writable: Bool
        let freeBytes: Int64?

        static func inspect(_ url: URL) -> Volume {
            let probe = Harness.existingAncestor(of: url)
            let values = try? probe.resourceValues(forKeys: [
                .volumeTypeNameKey, .volumeSupportsSparseFilesKey, .volumeMaximumFileSizeKey,
                .volumeSupportsCaseSensitiveNamesKey, .volumeIsReadOnlyKey
            ])
            return Volume(
                format: values?.volumeTypeName,
                sparse: values?.volumeSupportsSparseFiles == true,
                maximumFileSize: values?.volumeMaximumFileSize.map(Int64.init),
                caseSensitive: values?.volumeSupportsCaseSensitiveNames == true,
                writable: values?.volumeIsReadOnly != true && FileManager.default.isWritableFile(atPath: probe.path),
                freeBytes: Harness.freeBytes(at: probe)
            )
        }

        var name: String? {
            switch format?.lowercased() {
            case "msdos": return "MS-DOS (FAT)"
            case "exfat": return "exFAT"
            case "hfs": return "HFS+"
            default: return format?.uppercased()
            }
        }

        func problem(largestFile: Int64, requiredFree: Int64) -> Problem? {
            guard let maximumFileSize else { return .unsupportedFormat(name) }
            guard largestFile <= maximumFileSize else { return .fileTooLarge(name, largestFile, maximumFileSize) }
            guard writable else { return .notWritable }
            guard requiredFree > 0 else { return nil }
            guard let freeBytes, freeBytes >= requiredFree else {
                return .notEnoughSpace(needed: requiredFree, free: freeBytes ?? 0, fullSizeFormat: sparse ? nil : name)
            }
            return nil
        }

        func setupProblem(diskBytes: Int64) -> Problem? {
            if sparse {
                return problem(largestFile: diskBytes, requiredFree: freeBytes == nil ? 0 : Harness.setupRoomBytes)
            }
            let snapshotAndWorkingDisk = min(diskBytes, (Int64.max - spareBytes) / 2) * 2
            return problem(largestFile: diskBytes, requiredFree: max(Harness.setupRoomBytes, snapshotAndWorkingDisk + spareBytes))
        }
    }

    static func diskBytes(_ gigabytes: UInt64) throws -> Int64 {
        guard gigabytes <= UInt64(Int64.max >> 30) else { throw HarnessFailure("Invalid VM disk size") }
        return Int64(gigabytes) << 30
    }

    static func prepareDataDirectory(at url: URL) throws {
        let volume = try url.deletingLastPathComponent().resourceValues(forKeys: [.volumeSupportsAccessPermissionsKey])
        guard volume.volumeSupportsAccessPermissions == true else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return
        }
        if mkdir(url.path, 0o700) == 0 { return }
        guard errno == EEXIST else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTDIR))
        }
        tightenExistingDirectory(at: url)
    }

    private static func tightenExistingDirectory(at url: URL) {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & 0o777 != 0o700 else { return }
        _ = fchmod(fd, 0o700)
    }

    public enum Problem: Equatable {
        case insideDefault
        case sameLocation
        case nestedLocation
        case unsupportedFormat(String?)
        case fileTooLarge(String?, Int64, Int64)
        case caseConflict(String, String)
        case unreadable(String)
        case notWritable
        case notEnoughSpace(needed: Int64, free: Int64, fullSizeFormat: String? = nil)
    }

    public enum Warning: Equatable {
        case noSparseFiles(String)
    }

    public struct Check: Equatable {
        public let problem: Problem?
        public let warnings: [Warning]

        public init(problem: Problem?, warnings: [Warning]) {
            self.problem = problem
            self.warnings = warnings
        }
    }

    public enum Availability: Equatable {
        case local
        case available(volume: String?)
        case missing(volume: String)
    }

    public static func storageRoot(forPicked folder: URL, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let standardized = folder.standardizedFileURL
        if folderNames.contains(standardized.lastPathComponent) {
            return standardized
        }
        let folders = folderNames.map { standardized.appendingPathComponent($0, isDirectory: true) }
        return folders.first(where: exists) ?? folders[0]
    }

    public static func isInside(_ url: URL, _ parent: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let base = parent.standardizedFileURL.path
        return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    static func check(target: URL, defaultRoot: URL, current: URL, volume: Volume, neededBytes: Int64, largestFile: Int64) -> Check {
        let resolvedTarget = target.resolvingSymlinksInPath().standardizedFileURL
        let resolvedCurrent = current.resolvingSymlinksInPath().standardizedFileURL
        if resolvedTarget.path == resolvedCurrent.path || sameDirectory(target, current) {
            return Check(problem: .sameLocation, warnings: [])
        }
        let movingHome = target.standardizedFileURL.path == defaultRoot.standardizedFileURL.path
        if !movingHome, containsDirectory(resolvedTarget, in: defaultRoot) {
            return Check(problem: .insideDefault, warnings: [])
        }
        if containsDirectory(resolvedTarget, in: resolvedCurrent) || containsDirectory(resolvedCurrent, in: resolvedTarget) {
            return Check(problem: .nestedLocation, warnings: [])
        }
        if let problem = volume.problem(largestFile: largestFile, requiredFree: min(Int64.max - spareBytes, neededBytes) + spareBytes) {
            return Check(problem: problem, warnings: [])
        }
        let warnings: [Warning] = volume.sparse ? [] : volume.name.map { [.noSparseFiles($0)] } ?? []
        return Check(problem: nil, warnings: warnings)
    }

    private static func sameDirectory(_ first: URL, _ second: URL) -> Bool {
        var firstInfo = stat()
        var secondInfo = stat()
        guard stat(first.path, &firstInfo) == 0, stat(second.path, &secondInfo) == 0 else { return false }
        return firstInfo.st_dev == secondInfo.st_dev && firstInfo.st_ino == secondInfo.st_ino
    }

    static func containsDirectory(_ child: URL, in parent: URL) -> Bool {
        var directory = child.resolvingSymlinksInPath().standardizedFileURL
        let ancestor = parent.resolvingSymlinksInPath().standardizedFileURL
        if isInside(directory, ancestor) { return true }
        while directory.pathComponents.count > 1 {
            if sameDirectory(directory, ancestor) { return true }
            directory.deleteLastPathComponent()
        }
        return false
    }

    static func caseConflict(in paths: [String]) -> Problem? {
        var names = [String: String]()
        for path in paths {
            var prefix = ""
            for component in path.split(separator: "/") {
                prefix = prefix.isEmpty ? String(component) : prefix + "/" + component
                let folded = prefix.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
                if let previous = names[folded], previous != prefix { return .caseConflict(previous, prefix) }
                names[folded] = prefix
            }
        }
        return nil
    }

    static func sizeMessage(_ file: URL, expected: Int64, actual: Int64?, format: String?) -> CoreL10n.Message {
        let unknown = CoreL10n.message("common.status.unknown")
        return CoreL10n.message("vmStorage.fileSize", file.path, format as Any? ?? unknown,
                                expected, actual as Any? ?? unknown)
    }

    public static func volumeRoot(of url: URL) -> URL? {
        let components = url.standardizedFileURL.pathComponents
        guard components.count >= 3, components[1] == "Volumes" else {
            return nil
        }
        return URL(fileURLWithPath: "/Volumes/" + components[2], isDirectory: true)
    }

    public static func volumeName(of url: URL) -> String? {
        return volumeRoot(of: url)?.lastPathComponent
    }

    public static func availability(location: URL?, exists: (String) -> Bool) -> Availability {
        guard let location else {
            return .local
        }
        let volume = volumeRoot(of: location)
        if let volume, !exists(volume.path) {
            return .missing(volume: volume.lastPathComponent)
        }
        guard exists(location.path) else {
            return .missing(volume: volume?.lastPathComponent ?? location.lastPathComponent)
        }
        return .available(volume: volume?.lastPathComponent)
    }

    public static func matches(volume: URL, location: URL?) -> Bool {
        guard let location else {
            return false
        }
        return isInside(location, volume)
    }

    public static func isMissingMessage(_ value: String) -> Bool {
        return CoreL10n.languages.contains { language in
            let format = CoreL10n.string("vmStorage.drive.missing", language: language)
            let prefix = format.components(separatedBy: "%1$@").first ?? format
            return !prefix.isEmpty && value.hasPrefix(prefix)
        }
    }

    public static func missingMessage(volume: String, language: String? = nil) -> String {
        return CoreL10n.string("vmStorage.drive.missing", language: language, arguments: [volume])
    }

    public static func message(_ problem: Problem) -> String {
        message(problem, language: nil)
    }

    public static func message(_ problem: Problem, language: String?) -> String {
        switch problem {
        case .insideDefault:
            return CoreL10n.string("vmStorage.folder.outside", language: language)
        case .sameLocation:
            return CoreL10n.string("vmStorage.same", language: language)
        case .nestedLocation:
            return CoreL10n.string("vmStorage.nested", language: language)
        case let .unsupportedFormat(format):
            let name = format ?? CoreL10n.string("common.status.unknown", language: language)
            return CoreL10n.string("vmStorage.unsupportedFormat", language: language, arguments: [name])
        case let .fileTooLarge(format, needed, maximum):
            let name = format ?? CoreL10n.string("common.status.unknown", language: language)
            return CoreL10n.string("vmStorage.fileLimit", language: language, arguments: [name, String(maximum), String(needed)])
        case let .caseConflict(first, second):
            return CoreL10n.string("vmStorage.caseConflict", language: language, arguments: [first, second])
        case let .unreadable(reason):
            return reason
        case .notWritable:
            return CoreL10n.string("vmStorage.notWritable", language: language)
        case let .notEnoughSpace(needed, free, fullSizeFormat):
            let space = CoreL10n.string("vmStorage.space", language: language, arguments: [bytes(free), bytes(needed)])
            guard let fullSizeFormat else { return space }
            return space + " " + message(.noSparseFiles(fullSizeFormat), language: language)
        }
    }

    public static func message(_ warning: Warning) -> String {
        message(warning, language: nil)
    }

    public static func message(_ warning: Warning, language: String?) -> String {
        switch warning {
        case let .noSparseFiles(kind):
            return CoreL10n.string("vmStorage.sparse", language: language, arguments: [kind])
        }
    }

    public static func bytes(_ value: Int64) -> String {
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }
}
