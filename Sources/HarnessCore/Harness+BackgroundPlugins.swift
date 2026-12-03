import Foundation

public struct BackgroundInstall: Equatable {
    public let id: String
    public let name: String
    public var detail: String
    public var packageBytes: Int64 = 0
    public var modelBytes: Int64 = 0
    public var total: Int64?
    public var failure: String?

    public var bytes: Int64? {
        total.map { min(packageBytes + modelBytes, $0) }
    }

    public var isActive: Bool {
        failure == nil
    }

    static func starting(_ plugin: HarnessPlugin, detail: String) -> BackgroundInstall {
        var install = BackgroundInstall(id: plugin.id, name: plugin.localizedName, detail: detail)
        if plugin.id == HarnessPlugins.memoryId {
            install.total = HarnessPlugins.hindsightPackageBytes + MemoryModels.totalBytes
        }
        return install
    }
}

extension Harness {
    static let backgroundStartReason = "the background install didn't start"
    static let backgroundStartFailure = "plugins: " + backgroundStartReason

    static let backgroundTooLong = "it took too long"

    static func installsDefaultsInBackground(_ config: HarnessConfig) -> Bool {
        return config.internet
    }

    public var backgroundInstalls: [BackgroundInstall] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return backgroundInstallsValue
    }

    func backgroundDefaultPlugins() -> [HarnessPlugin] {
        guard paths.isProvisioned, paths.imageVersion >= GuestScripts.imageVersion else {
            return []
        }
        let store = plugins
        let defaults = HarnessPlugins.defaults.compactMap(resolvedPlugin)
        let addons = paths.goldenBase == nil ? defaults : defaults + [GoldenPacks.opencode]
        return addons.compactMap { plugin in
            let id = plugin.id
            let record = store.installed[id]
            let current = HarnessPlugins.isCurrent(plugin, installed: record?.signature)
            if current && record?.diskOnly != true {
                return nil
            }
            return current || !pluginFailureSkips(HarnessPlugins.signature(plugin)) ? plugin : nil
        }
    }

    func forgetDiskOnlyPlugins() {
        backgroundStoreLock.lock()
        var store = plugins
        let dropped = store.installed.filter { $0.value.diskOnly == true }.keys.sorted()
        if !dropped.isEmpty {
            for id in dropped {
                store.installed[id] = nil
            }
            try? store.save(to: paths.plugins)
        }
        backgroundStoreLock.unlock()
        guard !dropped.isEmpty else {
            return
        }
        journal.log("plugin", "\(dropped.joined(separator: ", ")) were only on the agent's previous disk; they install again in the background")
    }

    func beginBackgroundInstalls(_ plugins: [HarnessPlugin]) {
        let detail = CoreL10n.tr("setupProgress.installing.in.the.background")
        stateLock.lock()
        backgroundInstallsValue = plugins.map { BackgroundInstall.starting($0, detail: detail) }
        backgroundInstallsRound += 1
        let round = backgroundInstallsRound
        stateLock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + HarnessPlugins.backgroundLimit + HarnessPlugins.backgroundAgentWait) { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let late = self.backgroundInstallsRound == round ? self.backgroundInstallsValue.filter(\.isActive).map(\.id) : []
            self.stateLock.unlock()
            for id in late {
                self.handleBackgroundInstall("plugin \(id): failed: \(Harness.backgroundTooLong)", plugins: plugins)
            }
        }
        updateSetup { setup in
            for plugin in plugins {
                guard let step = SetupProgress.Step.allCases.first(where: { $0.pluginId == plugin.id }), setup.background.contains(step), setup[step].state == .pending else { continue }
                setup.begin(step, detail)
            }
        }
        journal.log("plugin", "the agent starts now; \(ListFormatter.localizedString(byJoining: plugins.map(\.name))) install in the background if this disk doesn't have them yet")
        if paths.goldenBase == nil, plugins.contains(where: { $0.id == HarnessPlugins.memoryId }) {
            memoryModelsChanged(memoryModels.state)
        }
        notify(onPhaseChange)
    }

    func packProgress(_ id: String, bytes: Int64, total: Int64) {
        stateLock.lock()
        if let index = backgroundInstallsValue.firstIndex(where: { $0.id == id && $0.isActive }) {
            backgroundInstallsValue[index].packageBytes = bytes
            backgroundInstallsValue[index].modelBytes = 0
            backgroundInstallsValue[index].total = total
        }
        stateLock.unlock()
        notify(onPhaseChange)
    }

    func memoryModelsChanged(_ state: MemoryModelStore.State) {
        var failed: String?
        stateLock.lock()
        if let index = backgroundInstallsValue.firstIndex(where: { $0.id == HarnessPlugins.memoryId && $0.isActive }) {
            switch state {
            case let .downloading(bytes, _):
                backgroundInstallsValue[index].modelBytes = bytes
            case .ready:
                backgroundInstallsValue[index].modelBytes = MemoryModels.totalBytes
            case let .failed(reason):
                backgroundInstallsValue[index].failure = reason
                failed = reason
            case .idle:
                break
            }
        }
        stateLock.unlock()
        if let failed, let memory = resolvedPlugin(id: HarnessPlugins.memoryId) {
            recordPluginFailure(HarnessPlugins.signature(memory))
            journal.log("plugin", "Deep Memory can't finish in the background (\(failed)); Try Again on Home or the next start tries again")
        }
        notify(onPhaseChange)
    }

    public func retryBackgroundInstalls() {
        stateLock.lock()
        let failed = backgroundInstallsValue.filter { !$0.isActive }
        backgroundInstallsValue.removeAll { !$0.isActive }
        stateLock.unlock()
        guard !failed.isEmpty else {
            return
        }
        clearPluginFailures()
        if paths.goldenBase == nil, failed.contains(where: { $0.id == HarnessPlugins.memoryId }) {
            memoryModels.start()
        }
        notify(onPhaseChange)
        restartWhenIdle(reason: "installing \(ListFormatter.localizedString(byJoining: failed.map(\.name))) again")
    }

    func handleBackgroundInstall(_ line: String, plugins: [HarnessPlugin]) {
        if line.hasPrefix(Harness.backgroundStartFailure) {
            for plugin in plugins {
                handleBackgroundInstall("plugin \(plugin.id): failed: \(Harness.backgroundStartReason)", plugins: plugins)
            }
            return
        }
        guard let plugin = plugins.first(where: { line.hasPrefix("plugin \($0.id): ") }) else {
            return
        }
        let text = String(line.dropFirst("plugin \(plugin.id): ".count))
        stateLock.lock()
        let index = backgroundInstallsValue.firstIndex { $0.id == plugin.id && $0.isActive }
        if let index, let marker = PluginInstallProgress.marker(in: text) {
            if marker.stage == .pip, let bytes = marker.bytes {
                backgroundInstallsValue[index].packageBytes = min(max(backgroundInstallsValue[index].packageBytes, bytes), marker.total ?? bytes)
            }
            stateLock.unlock()
            notify(onPhaseChange)
            return
        }
        stateLock.unlock()
        guard index != nil, !text.contains(PluginInstallProgress.marker) else {
            return
        }
        updateBackgroundSetup { $0.apply(guestLine: line) }
        switch BackgroundOutcome(text) {
        case .progress:
            if plugin.id == HarnessPlugins.memoryId, text == "using the background installer", (try? loadConfig().internet) == true { memoryModels.start() }
            stateLock.lock()
            if let index = backgroundInstallsValue.firstIndex(where: { $0.id == plugin.id && $0.isActive }) {
                backgroundInstallsValue[index].detail = SetupProgress.sentence(text)
                if text == "using the background installer" {
                    backgroundInstallsValue[index] = BackgroundInstall.starting(plugin, detail: SetupProgress.sentence(text))
                }
                if plugin.id == HarnessPlugins.memoryId, text == "downloading the search models" {
                    backgroundInstallsValue[index].packageBytes = HarnessPlugins.hindsightPackageBytes
                }
            }
            stateLock.unlock()
            notify(onPhaseChange)
        case let .finished(fresh):
            let signature = HarnessPlugins.signature(plugin)
            backgroundStoreLock.lock()
            var store = self.plugins
            if fresh || store.installed[plugin.id]?.signature != signature {
                store.installed[plugin.id] = PluginStore.Record(version: plugin.version, installedAt: Date(), signature: signature, diskOnly: true)
                try? store.save(to: paths.plugins)
            }
            backgroundStoreLock.unlock()
            endBackgroundInstall(plugin.id)
            if fresh {
                journal.log("plugin", "\(plugin.name) installed in the background; it stays on the agent's disk and installs again after a reset to the clean snapshot")
            }
        case let .failed(reason):
            recordPluginFailure(HarnessPlugins.signature(plugin))
            stateLock.lock()
            if let index = backgroundInstallsValue.firstIndex(where: { $0.id == plugin.id && $0.isActive }) {
                backgroundInstallsValue[index].failure = reason
            }
            stateLock.unlock()
            notify(onPhaseChange)
            journal.log("plugin", "\(plugin.name) didn't install in the background (\(reason)); it tries again when the agent starts next time")
        }
    }

    public var holdsAppUpdate: Bool {
        Harness.holdsAppUpdate(phase: phase, backgroundInstalling: backgroundInstalls.contains(where: \.isActive))
    }

    static func holdsAppUpdate(phase: HarnessPhase, backgroundInstalling: Bool) -> Bool {
        switch phase {
        case .provisioning, .installingPlugin, .starting:
            return true
        default:
            return backgroundInstalling
        }
    }

    func endBackgroundInstall(_ id: String) {
        stateLock.lock()
        backgroundInstallsValue.removeAll { $0.id == id }
        stateLock.unlock()
        notify(onPhaseChange)
    }

    func stopBackgroundInstalls() {
        stateLock.lock()
        let stopped = backgroundInstallsValue.filter(\.isActive)
        backgroundInstallsValue.removeAll(where: \.isActive)
        stateLock.unlock()
        guard !stopped.isEmpty else {
            return
        }
        journal.log("plugin", "the VM stopped before \(ListFormatter.localizedString(byJoining: stopped.map(\.name))) finished installing in the background; they continue when the agent starts next time")
        notify(onPhaseChange)
    }

    enum BackgroundOutcome: Equatable {
        case progress
        case finished(fresh: Bool)
        case failed(String)

        init(_ text: String) {
            if text == "installed" {
                self = .finished(fresh: true)
            } else if text == "present" {
                self = .finished(fresh: false)
            } else if text.hasPrefix("failed: ") {
                self = .failed(String(text.dropFirst("failed: ".count)))
            } else {
                self = .progress
            }
        }
    }
}
