import Foundation

extension Harness {
    static let designCacheKey = "dictator-design"

    func designModel() -> String? {
        guard let config = try? loadConfig() else {
            return nil
        }
        let provider = config.provider
        let listed = modelEffortStore.listed(provider: provider) ?? designModels.listed(provider: provider)
        if listed == nil, config.fastModel.isEmpty, !DesignModel.candidates(provider: provider, model: config.model).isEmpty, designModels.shouldList(provider: provider) {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self, case let .success(ids) = self.availableModels() else {
                    return
                }
                self.designModels.store(Set(ids), provider: provider)
                self.journal.log(DesignLane.channel, "\(ids.count) \(provider) models listed; design changes use \(DesignModel.pick(provider: provider, model: config.model, fastModel: "", listed: Set(ids)) ?? "the fast lane")")
            }
        }
        return designModels.model(provider: provider, model: config.model, fastModel: config.fastModel, listed: listed)
    }

    func makeDesignLane() -> DesignLane {
        let broker = self.broker
        let lane = DesignLane(action: { name, params in
            guard let data = try? JSONSerialization.data(withJSONObject: params) else {
                return .failure("parameters must be a json object")
            }
            return broker.call(action: name, paramsJSON: data, fromAgent: true)
        }, complete: { [weak self] system, user, route in
            guard let self, let proxy = self.currentProxy else {
                return .failure(HarnessFailure(CoreL10n.message("dictation.error.agentNotRunning")))
            }
            let provider = (try? self.loadConfig())?.provider ?? ""
            return proxy.quickCompletion(system: system, user: user, maxTokens: DesignModel.maxTokens, timeout: DesignModel.timeout, effort: "low", model: route, cacheKey: ["chatgpt", "openai"].contains(provider) ? Harness.designCacheKey : nil)
        }, sheets: designSheets, log: { [journal] line in
            journal.log(DesignLane.channel, line)
        })
        lane.chat = { [weak self] in
            guard let self else { return nil }
            self.stateLock.lock()
            let link = self.currentLink
            self.stateLock.unlock()
            guard let link else { return nil }
            return self.tasks.callerChat(link, tool: DesignTools.changeDesign)
        }
        lane.applied = { [weak self] change in
            self?.designChanges.note(change)
        }
        lane.describeModel = { [weak self] in
            self?.designModels.current.map { "\($0), lowest effort" } ?? "the fast lane"
        }
        lane.refuseModel = { [weak self] in
            self?.designModels.refuseCurrent()
        }
        return lane
    }

    func designHistory(_ action: String, screen: String) -> Result<[String: Any], HarnessFailure> {
        if isLockdown, !LockdownPolicy.allows(service: "telegram", tool: action) {
            return .failure(HarnessFailure(LockdownPolicy.refusal(service: "telegram", tool: action)))
        }
        var params: [String: Any] = ["id": screen]
        if action == "loom_goto" {
            params["version"] = 0
        }
        guard let data = try? JSONSerialization.data(withJSONObject: params) else {
            return .failure(HarnessFailure(CoreL10n.message("harness.TelegramBot.dictator.is.shutting.down")))
        }
        switch broker.call(action: action, paramsJSON: data, account: TelegramBotRunner.chat) {
        case let .success(body):
            journal.log(DesignLane.channel, "\(action) \(screen) from the bot's card")
            return .success((try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
        case let .failure(message):
            journal.log(DesignLane.channel, "\(action) \(screen) from the bot's card failed: \(message.prefix(200))")
            return .failure(HarnessFailure(message))
        }
    }
}
