import Foundation

extension Harness {
    func prepareGolden(config: HarnessConfig, completion: @escaping (Result<Void, Error>) -> Void, fallback: @escaping () -> Void) {
        setDetail(CoreL10n.tr("golden.check"))
        updateSetup {
            $0.beginGolden()
            $0.begin(.download, CoreL10n.tr("golden.check"))
        }
        func failed(_ error: Error) {
            if error is VMStopRequested {
                setPhase(idlePhase)
                completion(.failure(error))
                return
            }
            journal.log("golden", "\(HarnessMessage.diagnostic(error)); falling back to Debian provisioning")
            fallback()
        }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                var image = self.goldenImage()
                image.progress = { received, total in self.updateSetup { $0.downloaded(received, of: total) } }
                image.stage = { stage in
                    self.updateSetup {
                        switch stage {
                        case .downloading:
                            $0.begin(.download, "")
                        case .verifying:
                            $0.finish(.download)
                            $0.begin(.unpack, CoreL10n.tr("golden.verify"))
                        case let .unpacking(fraction):
                            $0.begin(.unpack, CoreL10n.tr("golden.expand"))
                            $0.setFraction(.unpack, fraction)
                        }
                    }
                }
                let fingerprint = try image.prepare(sizeGB: config.diskGB)
                self.askTelegramForPacks(image, base: fingerprint)
                DispatchQueue.main.async {
                    self.updateSetup {
                        $0.finish(.unpack)
                        $0.begin(.boot, CoreL10n.tr("golden.identity"))
                    }
                    self.goldenBoot(disk: self.paths.disk, script: GoldenGuest.personalize(base: fingerprint), timeout: 120) { result in
                        do {
                            _ = try result.get()
                            try self.saveGoldenSnapshot(fingerprint: fingerprint)
                            completion(.success(()))
                        } catch { failed(error) }
                    }
                }
            } catch { DispatchQueue.main.async { failed(error) } }
        }
    }

    func askTelegramForPacks(_ image: GoldenImage, base: String) {
        guard broker.isAppConnected, let catalog = try? image.trustedCatalog() else { return }
        let shared = TelegramAssets.sharedFolder(paths)
        for name in GoldenPacks.names {
            guard let layer = catalog.layers[name], layer.baseFingerprint == base,
                  TelegramAssets.archive(shared, name: name, fingerprint: layer.fingerprint).flatMap(TelegramAssets.regularFileSize) == nil,
                  TelegramAssets.regularFileSize(paths.cache.appendingPathComponent("assets/\(layer.directory)/\(layer.archive.name)")) != layer.archive.bytes else { continue }
            DispatchQueue.global(qos: .utility).async { [broker, journal] in
                journal.log("assets", "asking Telegram for \(name) \(layer.fingerprint) while the agent starts")
                _ = broker.notify(event: TelegramAssets.fetchEvent, params: TelegramAssets.request(name: name, fingerprint: layer.fingerprint, build: TelegramAssets.currentBuild), timeout: 15)
            }
        }
    }

    func goldenImage() -> GoldenImage {
        var image = GoldenImage(paths: paths, journal: journal)
        image.fetchFromTelegram = { [weak self] name, fingerprint, progress in
            guard let self else { return .failed("Dictator is quitting") }
            return self.fetchFromTelegram(name, fingerprint: fingerprint, progress: progress)
        }
        return image
    }

    func offlineInstallMarker(_ plugin: HarnessPlugin, base: String) -> URL {
        paths.cache.appendingPathComponent("offline-install-\(base)-\(HarnessPlugins.signature(plugin))")
    }

    func offlineDefaults() -> [HarnessPlugin] {
        guard let base = paths.goldenBase else { return pendingDefaultPlugins() }
        return backgroundDefaultPlugins().filter { plugin in
            let record = plugins.installed[plugin.id]
            return !HarnessPlugins.isCurrent(plugin, installed: record?.signature) &&
                (!GoldenPacks.supported(plugin) || FileManager.default.fileExists(atPath: offlineInstallMarker(plugin, base: base).path))
        }
    }

    func saveGoldenSnapshot(fingerprint: String) throws {
        try PluginStore().save(to: paths.plugins)
        try JSONSerialization.data(withJSONObject: ["version": GuestScripts.imageVersion, "goldenBase": fingerprint]).write(to: paths.imageInfo, options: .atomic)
        try Harness.replace(paths.baseDisk, with: paths.disk)
        try finishPendingRecoveryAfterRebuild()
        updateSetup {
            $0.finish(.boot)
            $0.begin(.start, CoreL10n.tr("golden.settings"))
        }
        setPhase(idlePhase)
        journal.log("golden", "personalized clean snapshot ready")
        liftGatewayBlockAfterRebuild(from: "the verified prebuilt base")
    }

    func goldenBoot(disk: URL, script: String, network: Bool = false, seed: Bool = false, directory: URL? = nil, timeout: TimeInterval, completion: @escaping (Result<[String], Error>) -> Void) {
        do {
            var config = try loadConfig()
            config.internet = network
            let proxy = ProxyServer(config: config, llmKey: nil, agentAPIKey: Harness.randomKey(), journal: journal, usageURL: nil)
            proxy.maintenanceScript = seed ? nil : script
            var received = [String]()
            var done = false
            let lock = NSLock()
            proxy.onGuestEvent = { line in
                guard line.hasPrefix("GOLDEN_") || line == GuestScripts.provisionSucceeded else { return }
                lock.lock()
                if received.count < 8 { received.append(String(line.prefix(1024))) }
                lock.unlock()
            }
            let vm = HarnessVirtualMachine(paths: paths, config: HarnessResources.setup(config, plugins: setupDefaults()), mode: seed ? .provision : network ? .maintenance : .run, proxy: proxy, journal: journal, disk: disk)
            vm.buildDirectory = directory
            machine = vm
            let limit = DispatchWorkItem { [weak vm] in vm?.stop(graceful: false) }
            vm.onStop = { [weak self, weak vm] error in
                guard let vm, !done else { return }
                done = true
                limit.cancel()
                vm.onStop = nil
                self?.machine = nil
                lock.lock()
                let lines = received
                lock.unlock()
                if let error {
                    completion(.failure(error))
                } else if vm.stopRequested {
                    completion(.failure(VMStopRequested()))
                } else if lines.contains(seed ? GuestScripts.provisionSucceeded : GoldenGuest.complete), !vm.wasForced {
                    completion(.success(lines))
                } else {
                    let failure = lines.first { $0.hasPrefix("GOLDEN_FAILED") } ?? "Golden image guest stopped before finishing"
                    completion(.failure(HarnessFailure(failure)))
                }
            }
            installSignalHandlers()
            try vm.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: limit)
        } catch {
            machine = nil
            completion(.failure(error))
        }
    }
}
