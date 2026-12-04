import Foundation
import Darwin

public struct VMStorageInfo: Equatable {
    public let location: URL
    public let isExternal: Bool
    public let volumeName: String?
    public let freeBytes: Int64?
    public let usedBytes: Int64
    public let availability: VMStorage.Availability
    public let fileSystem: String?
}

extension Harness {
    public func storageInfo() -> VMStorageInfo {
        let location = paths.storageRoot
        let availability = paths.storageAvailability
        let reachable: Bool
        if case .missing = availability {
            reachable = false
        } else {
            reachable = true
        }
        let volume = reachable ? storageVolume(location) : nil
        return VMStorageInfo(
            location: location,
            isExternal: paths.externalStorage != nil,
            volumeName: VMStorage.volumeName(of: location),
            freeBytes: volume?.freeBytes,
            usedBytes: reachable ? Harness.storageBytes(paths.storageRoot, allocated: true) : 0,
            availability: availability,
            fileSystem: volume?.format
        )
    }

    public func removeVM() -> Result<Int64, HarnessFailure> {
        guard !isRunning else {
            return .failure(HarnessFailure(CoreL10n.message("storage.stop.the.agent.before.removing.the.vm")))
        }
        if case let .missing(volume) = paths.storageAvailability {
            return .failure(HarnessFailure(CoreL10n.Message(english: VMStorage.missingMessage(volume: volume, language: "en"), localized: VMStorage.missingMessage(volume: volume))))
        }
        let models = memoryModels
        guard !isMovingStorage, models.beginStorageChange() else {
            return .failure(HarnessFailure(CoreL10n.message("storage.wait.until.the.agent.s.setup.or.update.finishes")))
        }
        defer { models.endStorageChange() }
        let removed = [paths.vm, paths.cache].filter { FileManager.default.fileExists(atPath: $0.path) }
        let freed = Harness.storageBytes(paths.storageRoot, allocated: true)
        do {
            for url in removed {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            return .failure(HarnessFailure(CoreL10n.message("storage.the.vm.couldn.t.be.removed", error.localizedDescription)))
        }
        memoryModels = makeMemoryModelStore()
        try? FileManager.default.removeItem(at: paths.sessions)
        journal.log("reset", "the VM was removed from \(paths.storageRoot.path) (\(VMStorage.bytes(freed)) freed); settings, keys and memory are kept, Set Up VM builds a new one")
        setPhase(idlePhase)
        return .success(freed)
    }

    public func noteStorageChanged() {
        guard !isRunning else {
            return
        }
        if let problem = paths.storageProblem {
            journal.log("storage", problem)
            setPhase(.failed, paths.localizedStorageProblem ?? problem)
        } else if phase == .failed, VMStorage.isMissingMessage(phaseDetail) {
            try? paths.prepare()
            journal.log("storage", "the VM's drive is back")
            setPhase(idlePhase)
        }
    }

    public func checkStorageMove(to folder: URL?) -> (target: URL, check: VMStorage.Check) {
        let plan = storageMovePlan(to: folder)
        return (plan.target, plan.check)
    }

    private struct StorageFile {
        let path: String
        let size: Int64
        let allocated: Int64
    }

    private func storageMovePlan(to folder: URL?) -> (target: URL, check: VMStorage.Check, files: [StorageFile], volume: VMStorage.Volume) {
        let target = folder.map { VMStorage.storageRoot(forPicked: $0) } ?? paths.root
        let volume = storageVolume(target)
        do {
            let files = try Harness.storageFiles(in: paths.storageRoot)
            let needed = files.reduce(Int64(0)) { $0 + (volume.sparse ? $1.allocated : $1.size) }
            let disk = try VMStorage.diskBytes(loadConfig().diskGB)
            let largest = max(disk, files.map(\.size).max() ?? 0)
            var check = VMStorage.check(target: target, defaultRoot: paths.root, current: paths.storageRoot, volume: volume, neededBytes: needed, largestFile: largest)
            if check.problem == nil {
                let setup = files.isEmpty ? volume.setupProblem(diskBytes: disk) : nil
                if let problem = setup ?? (volume.caseSensitive ? nil : VMStorage.caseConflict(in: files.map(\.path))) {
                    check = VMStorage.Check(problem: problem, warnings: [])
                }
            }
            if let problem = check.problem {
                journal.log("storage", VMStorage.message(problem, language: "en"))
            }
            return (target, check, files, volume)
        } catch {
            journal.log("storage", HarnessMessage.diagnostic(error))
            return (target, VMStorage.Check(problem: .unreadable(HarnessMessage.text(error)), warnings: []), [], volume)
        }
    }

    public var isMovingStorage: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return storageMoving
    }

    static var movingText: CoreL10n.Message { CoreL10n.message("storage.dictator.is.moving.the.agent.s.files.it.can") }

    static let movingMessage = "Dictator is moving the agent's files; it can start once that's done."

    public func moveStorage(to folder: URL?, progress: @escaping (Double) -> Void) -> Result<URL, HarnessFailure> {
        guard !isRunning else {
            return .failure(HarnessFailure(CoreL10n.message("storage.stop.the.agent.before.moving.its.vm")))
        }
        stateLock.lock()
        guard !storageMoving, !updateRunning, phaseValue != .provisioning, phaseValue != .installingPlugin, phaseValue != .starting else {
            stateLock.unlock()
            return .failure(HarnessFailure(CoreL10n.message("storage.wait.until.the.agent.s.setup.or.update.finishes")))
        }
        storageMoving = true
        stateLock.unlock()
        defer {
            stateLock.lock()
            storageMoving = false
            stateLock.unlock()
        }
        guard !isRunning else {
            return .failure(HarnessFailure(CoreL10n.message("storage.stop.the.agent.before.moving.its.vm")))
        }
        if let problem = paths.storageProblem {
            return .failure(HarnessFailure(CoreL10n.Message(english: problem, localized: paths.localizedStorageProblem ?? problem)))
        }
        let (target, check, files, volume) = storageMovePlan(to: folder)
        if let problem = check.problem {
            return .failure(HarnessFailure(CoreL10n.Message(english: VMStorage.message(problem, language: "en"), localized: VMStorage.message(problem))))
        }
        let models = memoryModels
        guard models.beginStorageChange() else {
            return .failure(HarnessFailure(CoreL10n.message("storage.wait.until.the.agent.s.setup.or.update.finishes")))
        }
        defer { models.endStorageChange() }
        let source = paths.storageRoot
        let manager = FileManager.default
        let backup = target.appendingPathComponent(".move-\(UUID().uuidString)", isDirectory: true)
        var saved: [URL] = []
        var created: [URL] = []
        do {
            try manager.createDirectory(at: target, withIntermediateDirectories: true)
            for directory in VMStorage.movedDirectories {
                let to = target.appendingPathComponent(directory, isDirectory: true)
                for name in VMStorage.movedDirectories {
                    let from = source.appendingPathComponent(name, isDirectory: true)
                    if VMStorage.containsDirectory(from, in: to) || VMStorage.containsDirectory(to, in: from) {
                        throw HarnessFailure(CoreL10n.message("vmStorage.nested"))
                    }
                }
            }
            for directory in VMStorage.movedDirectories {
                let to = target.appendingPathComponent(directory, isDirectory: true)
                if manager.fileExists(atPath: to.path) {
                    if saved.isEmpty { try VMStorage.prepareDataDirectory(at: backup) }
                    try manager.moveItem(at: to, to: backup.appendingPathComponent(directory))
                    saved.append(to)
                }
                try VMStorage.prepareDataDirectory(at: to)
                created.append(to)
            }
            let total = max(1, files.reduce(0) { $0 + $1.size })
            var done: Int64 = 0
            journal.log("storage", "moving the VM from \(source.path) to \(target.path) (\(VMStorage.bytes(total)))")
            func verify(_ file: StorageFile) throws {
                let to = target.appendingPathComponent(file.path)
                let actual = TelegramAssets.regularFileSize(to)
                guard actual == file.size else {
                    throw HarnessFailure(VMStorage.sizeMessage(to, expected: file.size, actual: actual, format: volume.name))
                }
            }
            for file in files {
                let from = source.appendingPathComponent(file.path)
                let to = target.appendingPathComponent(file.path)
                try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                let finished = Harness.watchCopy(of: to, base: done, total: total, progress: progress)
                let status = copyfile(from.path, to.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_DATA_SPARSE | COPYFILE_EXCL))
                let code = errno
                finished()
                guard status == 0 else {
                    let size = VMStorage.sizeMessage(to, expected: file.size, actual: TelegramAssets.regularFileSize(to), format: volume.name)
                    journal.log("storage", size.english)
                    throw HarnessFailure(CoreL10n.message("storage.couldn.t.copy", file.path, String(cString: strerror(code))))
                }
                try verify(file)
                done += file.size
                progress(Double(done) / Double(total))
            }
            for file in try Harness.storageFiles(in: source) {
                try verify(file)
            }
            try changeConfig { $0.vmLocation = folder == nil ? "" : target.path }
            paths.useStorage(folder == nil ? nil : target)
        } catch {
            for directory in created {
                try? manager.removeItem(at: directory)
            }
            for directory in saved {
                let original = backup.appendingPathComponent(directory.lastPathComponent)
                do {
                    try manager.moveItem(at: original, to: directory)
                } catch {
                    journal.log("storage", "kept the previous destination at \(original.path) after restore failed: \(error)")
                }
            }
            if (try? manager.contentsOfDirectory(atPath: backup.path))?.isEmpty == true {
                try? manager.removeItem(at: backup)
            }
            journal.log("storage", "moving the VM failed: \(error)")
            return .failure(error as? HarnessFailure ?? HarnessFailure(error))
        }
        memoryModels = makeMemoryModelStore()
        if !saved.isEmpty { try? manager.removeItem(at: backup) }
        for directory in VMStorage.movedDirectories {
            try? manager.removeItem(at: source.appendingPathComponent(directory, isDirectory: true))
        }
        if VMStorage.folderNames.contains(source.lastPathComponent), (try? manager.contentsOfDirectory(atPath: source.path))?.filter({ $0 != ".DS_Store" }).isEmpty ?? false {
            try? manager.removeItem(at: source)
        }
        journal.log("storage", "the VM now lives in \(target.path)")
        return .success(target)
    }

    static func watchCopy(of destination: URL, base: Int64, total: Int64, progress: @escaping (Double) -> Void) -> () -> Void {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler {
            let copied = Harness.allocatedSize(destination)
            progress(min(1, Double(base + copied) / Double(total)))
        }
        timer.resume()
        return { timer.cancel() }
    }

    private static func storageFiles(in root: URL) throws -> [StorageFile] {
        let manager = FileManager.default
        var files = [StorageFile]()
        for name in VMStorage.movedDirectories {
            let directory = root.appendingPathComponent(name).resolvingSymlinksInPath()
            let relatives: [String]
            do {
                relatives = try manager.subpathsOfDirectory(atPath: directory.path)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                _ = try root.checkResourceIsReachable()
                continue
            }
            for relative in relatives.sorted() {
                let url = directory.appendingPathComponent(relative)
                var info = stat()
                guard lstat(url.path, &info) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
                }
                guard info.st_mode & S_IFMT == S_IFREG else { continue }
                let size = info.st_size
                let allocated = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize
                files.append(StorageFile(path: name + "/" + relative, size: size, allocated: allocated.map(Int64.init) ?? size))
            }
        }
        return files
    }

    static func logicalSize(_ url: URL) -> Int64 {
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    static func allocatedSize(_ url: URL) -> Int64 {
        return Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
    }

    static func storageBytes(_ root: URL, allocated: Bool) -> Int64 {
        let sizeKey: URLResourceKey = allocated ? .totalFileAllocatedSizeKey : .fileSizeKey
        let keys: Set<URLResourceKey> = [.isRegularFileKey, sizeKey]
        var total: Int64 = 0
        for directory in VMStorage.movedDirectories {
            let base = root.appendingPathComponent(directory, isDirectory: true).resolvingSymlinksInPath()
            guard let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: Array(keys)) else {
                continue
            }
            for case let file as URL in files {
                guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else {
                    continue
                }
                total += Int64((allocated ? values.totalFileAllocatedSize : values.fileSize) ?? 0)
            }
        }
        return total
    }

    static func existingAncestor(of url: URL) -> URL {
        var current = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: current.path), current.pathComponents.count > 1 {
            current.deleteLastPathComponent()
        }
        return current
    }

    static func freeBytes(at url: URL) -> Int64? {
        let values = try? existingAncestor(of: url).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}
