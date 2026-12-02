import AppKit
import HarnessCore

extension HarnessController {
    static let telegramAppScanInterval: (visible: TimeInterval, hidden: TimeInterval) = (5, 30)

    func refreshTelegramApp(connected: Bool, force: Bool = false) {
        guard !connected else {
            telegramAppScanTask?.cancel()
            telegramAppScanTask = nil
            telegramAppScan = nil
            if telegramAppProblem != nil {
                telegramAppProblem = nil
            }
            return
        }
        let now = Date()
        if !force, let last = telegramAppScan, now.timeIntervalSince(last) < (refreshesOften ? HarnessController.telegramAppScanInterval.visible : HarnessController.telegramAppScanInterval.hidden) {
            return
        }
        telegramAppScan = now
        let identifiers = TelegramApps.allBundleIdentifiers
        let running = identifiers.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }.filter { !$0.isTerminated }.compactMap(\.bundleURL)
        let refused = ClientPeer.refusedRecently().compactMap { NSRunningApplication(processIdentifier: $0) }.filter { identifiers.contains($0.bundleIdentifier ?? "") }.compactMap(\.bundleURL)
        scanTelegramApp {
            TelegramApps.problem(installed: TelegramApps.installed(), running: running.compactMap { TelegramApps.app(at: $0) }, refused: refused.compactMap { TelegramApps.app(at: $0) }, connected: false)
        }
    }

    @discardableResult
    func scanTelegramApp(_ scan: @escaping @Sendable () -> TelegramAppProblem?) -> Task<Void, Never> {
        telegramAppScanTask?.cancel()
        let task = Task.detached(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }
            let problem = scan()
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, !self.telegramConnected, self.telegramAppProblem != problem else {
                    return
                }
                self.telegramAppProblem = problem
            }
        }
        telegramAppScanTask = task
        return task
    }

    func getTelegramForTeleharness() {
        if let rehearsal {
            rehearsal.fixTelegram()
            return
        }
        NSWorkspace.shared.open(TelegramApps.downloadWebURL)
    }

    func switchToHarnessTelegram(from wrong: TelegramApp, to harness: TelegramApp) {
        if let rehearsal {
            rehearsal.fixTelegram()
            return
        }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: wrong.bundleIdentifier).filter { $0.bundleURL?.standardizedFileURL == wrong.url }
        instances.forEach { $0.terminate() }
        Task { @MainActor [weak self] in
            for _ in 0 ..< 60 where instances.contains(where: { !$0.isTerminated }) {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard let self else {
                return
            }
            guard !instances.contains(where: { !$0.isTerminated }) else {
                self.message = L10n.tr("harnessController.TelegramApp.quit.first.then.open.the.telegram.build.for", L10n.argument(wrong.title))
                return
            }
            NSWorkspace.shared.openApplication(at: harness.url, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else {
                    return
                }
                Task { @MainActor [weak self] in
                    self?.message = L10n.tr("harnessController.TelegramApp.couldn.t.open.the.telegram.build.for.dictator", L10n.argument(error.localizedDescription))
                }
            }
            self.refreshTelegramApp(connected: self.telegramConnected, force: true)
        }
    }
}
