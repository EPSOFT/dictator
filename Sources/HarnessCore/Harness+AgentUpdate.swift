import Foundation
import Darwin

extension Harness {
    public static let restorePointLifetime: TimeInterval = 24 * 60 * 60
    public static let updateRoomBytes: Int64 = 2 * 1024 * 1024 * 1024
    static let integrityBlocker = "the integrity check keeps the agent off; rebuild the VM instead"
    static let pendingRecoveryBlocker = "Hermes recovery is pending. Start the agent again to restore its disk."

    var hasPendingUpdateRecovery: Bool {
        return FileManager.default.fileExists(atPath: paths.updateInProgress.path)
    }

    public var agentInstall: AgentInstall? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return agentInstallValue
    }

    func setAgentInstall(_ value: AgentInstall?) {
        stateLock.lock()
        agentInstallValue = value
        stateLock.unlock()
    }

    public var updateBlocker: String? {
        if case let .missing(volume) = paths.storageAvailability {
            return VMStorage.missingMessage(volume: volume, language: "en")
        }
        guard paths.isProvisioned else {
            return "set up the VM first"
        }
        if (try? loadConfig())?.gatewayBlocked == true {
            return Harness.integrityBlocker
        }
        if hasPendingUpdateRecovery {
            return Harness.pendingRecoveryBlocker
        }
        switch phase {
        case .provisioning:
            return "the VM is being set up"
        case .installingPlugin:
            return "a plugin is being installed"
        case .ready:
            return nil
        default:
            return "start the agent first"
        }
    }

    public var localizedUpdateBlocker: String? {
        if case let .missing(volume) = paths.storageAvailability {
            return VMStorage.missingMessage(volume: volume)
        }
        switch updateBlocker {
        case "set up the VM first": return CoreL10n.tr("agentUpdate.set.up.the.vm.first")
        case "the VM is being set up": return CoreL10n.tr("agentUpdate.the.vm.is.being.set.up")
        case "a plugin is being installed": return CoreL10n.tr("agentUpdate.a.plugin.is.being.installed")
        case "start the agent first": return CoreL10n.tr("agentUpdate.start.the.agent.first")
        case Harness.integrityBlocker: return CoreL10n.tr("agentUpdate.the.integrity.check.keeps.the.agent.off")
        case Harness.pendingRecoveryBlocker: return CoreL10n.tr("agentUpdate.pendingRecovery")
        default: return updateBlocker
        }
    }

    public var desiredAgent: HermesRelease? {
        guard let config = try? loadConfig(), HermesInstaller.isTag(config.agentVersion) else {
            return nil
        }
        return HermesRelease(tag: config.agentVersion, commit: config.agentCommit.isEmpty ? nil : config.agentCommit, url: "https://github.com/\(HermesReleases.repository)/releases/tag/\(config.agentVersion)")
    }

    public func unblockGatewayAnyway() -> Result<Void, HarnessFailure> {
        if case let .failure(error) = runIntegrity("unblock_gateway", input: nil) {
            journal.log("guard", "couldn't clear the gateway block: \(error.message)")
            return .failure(error)
        }
        journal.log("guard", "the owner started the agent although the integrity check had blocked it")
        _ = try? changeConfig { config in
            config.gatewayBlocked = false
            return config
        }
        return .success(())
    }

    public func recordAgentUpdate(_ release: HermesRelease) {
        try? changeConfig { config in
            config.agentVersion = release.tag
            config.agentCommit = release.commit ?? ""
            if let failed = AgentVersion(config.agentFailedVersion), let version = release.version, version < failed {
                return
            }
            config.agentFailedVersion = ""
        }
    }

    public func recordAgentUpdateFailure(_ release: HermesRelease) {
        try? changeConfig { config in
            config.agentFailedVersion = release.tag
        }
    }

    public func updatesAutomatically(to release: HermesRelease) -> Bool {
        return (try? loadConfig().agentFailedVersion) != release.tag
    }

    public func setAutoUpdateAgent(_ enabled: Bool) throws {
        let changed = try changeConfig { config -> Bool in
            guard config.autoUpdateAgent != enabled else {
                return false
            }
            config.autoUpdateAgent = enabled
            return true
        }
        guard changed else {
            return
        }
        journal.log("update", enabled ? "Hermes updates itself at night when idle" : "Hermes updates only when you ask")
    }

    public func probeAgent() -> AgentInstall? {
        guard case let .success(result) = vmRun(HermesInstaller.probeCommand, timeout: 30, logged: false), result.code == 0 else {
            return nil
        }
        let install = AgentInstall.parse(result.output)
        setAgentInstall(install)
        return install
    }

    func checkAgentAfterBoot(_ link: AgentLink) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var waited = 0
            while let self, self.isCurrent(link), !self.widgetRunner.isAppConnected, waited < 90 {
                Thread.sleep(forTimeInterval: 2)
                waited += 2
            }
            guard let self, self.isCurrent(link), let install = self.probeAgent() else {
                return
            }
            let commit = install.commit.map { " (\($0.prefix(12)))" } ?? ""
            self.journal.log("agent", "Hermes \(install.label)\(commit)")
            if let desired = self.desiredAgent, let wanted = desired.version, let installed = install.version, installed < wanted {
                self.journal.log("update", "Hermes \(installed) is older than \(wanted), the version it was updated to (the VM was reset or rebuilt); bringing it back up with a restore point")
                self.onAgentBehind?(desired)
            }
        }
    }

    public func makeUpdateRestorePoint() -> Result<Void, HarnessFailure> {
        guard !isRunning else {
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.the.vm.is.still.running")))
        }
        guard !hasPendingUpdateRecovery else {
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.pendingRecovery")))
        }
        let target = paths.diskBeforeUpdate
        if case let .failure(error) = replaceUpdateDisk(from: paths.disk, at: target) {
            return .failure(error)
        }
        let made = Date()
        try? FileManager.default.setAttributes([.creationDate: made, .modificationDate: made], ofItemAtPath: target.path)
        let marker = paths.updateInProgress.appendingPathExtension("tmp")
        defer { unlink(marker.path) }
        do {
            try Data([1]).write(to: marker, options: .atomic)
        } catch {
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.couldNotRecordRecovery", error.localizedDescription)))
        }
        let markerError = publishUpdateMarker(marker)
        guard markerError == 0 else {
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.couldNotRecordRecovery", String(cString: strerror(markerError)))))
        }
        journal.log("update", "restore point made (\(target.lastPathComponent))")
        return .success(())
    }

    func publishUpdateMarker(_ marker: URL, exclusiveRename: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }) -> Int32 {
        let target = paths.updateInProgress.path
        if exclusiveRename(marker.path, target) == 0 {
            return 0
        }
        let exclusiveRenameError = errno
        guard exclusiveRenameError == ENOTSUP else {
            return exclusiveRenameError
        }
        var existing = stat()
        if lstat(target, &existing) == 0 {
            return EEXIST
        }
        guard errno == ENOENT else {
            return errno
        }
        return rename(marker.path, target) == 0 ? 0 : errno
    }

    @discardableResult
    func recoverInterruptedUpdate() -> Result<Void, HarnessFailure> {
        guard hasPendingUpdateRecovery, !isRunningUpdate else {
            return .success(())
        }
        if !hasUpdateRestorePoint, hasLegacyRecoveryWithWorkingDisk() {
            return finishAgentUpdate()
        }
        let result = restoreUpdateRestorePoint()
        switch result {
        case .success:
            journal.log("update", "an agent update was cut off (Dictator quit or the Mac lost power); the agent's disk from before it is back")
            incidents.report(CoreL10n.tr("agentUpdate.an.agent.update.was.interrupted"), CoreL10n.tr("agentUpdate.dictator.put.the.agent.back.the.way.it"))
        case let .failure(error):
            journal.log("update", "an agent update was cut off and the disk from before it couldn't be put back: \(error.message)")
        }
        return result
    }

    private func hasLegacyRecoveryWithWorkingDisk() -> Bool {
        var marker = stat()
        var disk = stat()
        return lstat(paths.updateInProgress.path, &marker) == 0
            && (marker.st_mode & S_IFMT) == S_IFREG && marker.st_size == 0
            && lstat(paths.disk.path, &disk) == 0 && (disk.st_mode & S_IFMT) == S_IFREG
    }

    public func restoreUpdateRestorePoint() -> Result<Void, HarnessFailure> {
        guard !isRunning else {
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.the.vm.is.still.running")))
        }
        guard hasUpdateRestorePoint else {
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.the.restore.point.is.missing")))
        }
        if case let .failure(error) = replaceUpdateDisk(from: paths.diskBeforeUpdate, at: paths.disk) {
            return .failure(error)
        }
        if case let .failure(error) = removeUpdateMarker(paths.runningMarker) {
            return .failure(error)
        }
        if case let .failure(error) = finishAgentUpdate() {
            return .failure(error)
        }
        try? FileManager.default.removeItem(at: paths.diskBeforeUpdate)
        journal.log("update", "the VM disk from before the update is back")
        return .success(())
    }

    private func replaceUpdateDisk(from source: URL, at target: URL) -> Result<Void, HarnessFailure> {
        let temporary = target.appendingPathExtension("update-tmp")
        defer { unlink(temporary.path) }
        if unlink(temporary.path) != 0, errno != ENOENT {
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.copying.the.vm.disk.failed", String(cString: strerror(errno)))))
        }
        let status = copyfile(source.path, temporary.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_DATA_SPARSE))
        guard status == 0, Harness.logicalSize(temporary) == Harness.logicalSize(source) else {
            let reason = status == 0 ? String(cString: strerror(EIO)) : String(cString: strerror(errno))
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.copying.the.vm.disk.failed", reason)))
        }
        guard rename(temporary.path, target.path) == 0 else {
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.putting.the.vm.disk.back.failed", String(cString: strerror(errno)))))
        }
        return .success(())
    }

    public var hasUpdateRestorePoint: Bool {
        return FileManager.default.fileExists(atPath: paths.diskBeforeUpdate.path)
    }

    func settleUpdateRestorePoint(realTurn: Bool, now: Date = Date()) {
        guard !isRunningUpdate, !hasPendingUpdateRecovery,
              let attributes = try? FileManager.default.attributesOfItem(atPath: paths.diskBeforeUpdate.path) else {
            return
        }
        let created = attributes[.creationDate] as? Date ?? now
        guard realTurn || now.timeIntervalSince(created) >= Harness.restorePointLifetime else {
            return
        }
        try? FileManager.default.removeItem(at: paths.diskBeforeUpdate)
        journal.log("update", realTurn ? "the updated agent answered a real message; the restore point is removed" : "the restore point is a day old and removed")
    }

    public var isRunningUpdate: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return updateRunning
    }

    public func beginUpdate() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !updateRunning, !storageMoving else {
            return false
        }
        updateRunning = true
        integrity.pauseForMaintenance()
        return true
    }

    public func endUpdate() {
        stateLock.lock()
        updateRunning = false
        stateLock.unlock()
        integrity.resumeAfterMaintenance()
    }

    func finishPendingRecoveryAfterRebuild() throws {
        guard hasPendingUpdateRecovery else {
            return
        }
        if hasUpdateRestorePoint {
            Harness.markKept(paths.diskBeforeUpdate, now: Date())
        }
        try finishAgentUpdate().get()
        journal.log("update", "pending Hermes recovery ended after a clean VM snapshot was saved")
    }

    public func finishAgentUpdate() -> Result<Void, HarnessFailure> {
        return removeUpdateMarker(paths.updateInProgress)
    }

    private func removeUpdateMarker(_ url: URL) -> Result<Void, HarnessFailure> {
        if unlink(url.path) == 0 || errno == ENOENT {
            return .success(())
        }
        return .failure(HarnessFailure(CoreL10n.message("agentUpdate.couldNotRemoveRecoveryMarker", url.lastPathComponent, String(cString: strerror(errno)))))
    }

    public func smokeTurn() -> Result<Void, HarnessFailure> {
        stateLock.lock()
        let link = currentLink
        stateLock.unlock()
        guard let link, link.waitUntilReady(timeout: 120) else {
            return .failure(HarnessFailure(CoreL10n.message("agentUpdate.the.agent.isn.t.answering.health")))
        }
        let key = EvalChats.prefix + String(format: "%016d", Int(Date().timeIntervalSince1970))
        do {
            let reply = try link.message(chat: key, text: "This is Dictator checking that you work after an update. Reply with the single word ok and nothing else.", remember: false, record: false)
            guard reply.sessionId != nil else {
                return .failure(HarnessFailure(CoreL10n.message("agentUpdate.the.reply.had.no.session.id")))
            }
            guard reply.text.lowercased().contains("ok") else {
                return .failure(HarnessFailure(CoreL10n.message("agentUpdate.the.reply.was", reply.text.prefix(80))))
            }
            return .success(())
        } catch {
            return .failure(HarnessFailure((error as? AgentLinkError)?.description ?? "\(error)"))
        }
    }
}

public final class HarnessUpdateDriver: AgentUpdateDriver {
    private let harness: Harness
    private let stop: () -> Result<Void, HarnessFailure>
    private let start: () -> Result<Void, HarnessFailure>

    public init(harness: Harness, stop: @escaping () -> Result<Void, HarnessFailure>, start: @escaping () -> Result<Void, HarnessFailure>) {
        self.harness = harness
        self.stop = stop
        self.start = start
    }

    public var blocker: String? {
        return harness.updateBlocker
    }

    public var localizedBlocker: String? {
        return harness.localizedUpdateBlocker
    }

    public var isIdle: Bool {
        return harness.isIdle
    }

    public func hasRoom() -> Bool {
        return (Harness.freeBytes(at: harness.paths.storageRoot) ?? 0) >= Harness.updateRoomBytes
    }

    public func stopVM() -> Result<Void, HarnessFailure> {
        return stop()
    }

    public func startVM() -> Result<Void, HarnessFailure> {
        return start()
    }

    public func makeRestorePoint() -> Result<Void, HarnessFailure> {
        return harness.makeUpdateRestorePoint()
    }

    public func restoreRestorePoint() -> Result<Void, HarnessFailure> {
        return harness.restoreUpdateRestorePoint()
    }

    public func finishUpdate() -> Result<Void, HarnessFailure> {
        return harness.finishAgentUpdate()
    }

    public func run(_ command: String, timeout: Int) -> Result<VMCommandResult, HarnessFailure> {
        return harness.vmRun(command, timeout: timeout, logged: false)
    }

    public func smokeTurn() -> Result<Void, HarnessFailure> {
        return harness.smokeTurn()
    }

    public func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    public func log(_ text: String) {
        harness.journal.log("update", text)
    }
}
