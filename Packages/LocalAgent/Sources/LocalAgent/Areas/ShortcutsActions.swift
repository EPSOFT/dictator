import Localization
import Foundation
import TelegramContext

public protocol LocalAgentShortcutsEnvironment: AnyObject {
    func withShortcuts<T>(_ body: (AIShortcutStore) -> T) -> T?
    func showShortcutScreen(_ screen: String) -> Int?
    func runShortcut(_ id: String, peer: Int64, timeout: TimeInterval) -> Result<AIShortcutOutcome, LocalAgentActionError>?
}

public extension LocalAgentShortcutsEnvironment {
    func withShortcuts<T>(_ body: (AIShortcutStore) -> T) -> T? {
        return nil
    }

    func showShortcutScreen(_ screen: String) -> Int? {
        return nil
    }

    func runShortcut(_ id: String, peer: Int64, timeout: TimeInterval) -> Result<AIShortcutOutcome, LocalAgentActionError>? {
        return nil
    }
}

extension LocalAgentActionDispatcher {
    static let shortcutActions: Set<String> = ["list_shortcuts", "save_shortcut", "pin_shortcut", "delete_shortcut", "shortcut_screen", "run_shortcut"]
    static let shortcutScreens: Set<String> = ["library", "editor", "none"]
    static let refusedInIncomingSessions: Set<String> = ["save_shortcut", "pin_shortcut", "delete_shortcut", "run_shortcut"]

    func performShortcuts(action: String, params: [String: Any], rule: LocalAgentRule, permissions: LocalAgentPermissions) -> Result<Any, LocalAgentActionError>? {
        guard LocalAgentActionDispatcher.shortcutActions.contains(action) else {
            return nil
        }
        if fromHook, LocalAgentActionDispatcher.refusedInIncomingSessions.contains(action) {
            return .failure(.failed(L.shortcutsActions.notInIncomingSession))
        }
        if action == "shortcut_screen" {
            let screen = params["show"] as? String ?? "library"
            guard LocalAgentActionDispatcher.shortcutScreens.contains(screen) else {
                return .failure(.invalid(L.shortcutsActions.invalidScreen))
            }
            guard let closed = environment.showShortcutScreen(screen) else {
                return .failure(.failed(L.shortcutsActions.unavailable))
            }
            return .success(["shown": screen, "closed": closed, "note": L.shortcutsActions.currentScreenNote])
        }
        if action == "run_shortcut" {
            return runShortcut(params, rule: rule, permissions: permissions)
        }
        let unavailable: Result<Any, LocalAgentActionError> = .failure(.failed(L.shortcutsActions.unavailable))
        switch action {
        case "list_shortcuts":
            return environment.withShortcuts { store in
                self.listShortcuts(store)
            } ?? unavailable
        case "save_shortcut":
            return saveShortcut(params, rule: rule)
        case "pin_shortcut":
            guard let id = params["id"] as? String, !id.isEmpty else {
                return .failure(.invalid(L.shortcutsActions.idRequired))
            }
            let remove = params["remove"] as? Bool ?? false
            return pinShortcut(id, remove: remove)
        default:
            guard let id = params["id"] as? String, !id.isEmpty else {
                return .failure(.invalid(L.shortcutsActions.idRequired))
            }
            guard let shortcut = environment.withShortcuts({ $0.shortcuts.first { $0.id == id } }) else {
                return unavailable
            }
            guard let shortcut else {
                return .failure(.invalid(L.shortcutsActions.savedShortcutNotFound(id)))
            }
            return confirmIfNeeded(rule, request(L.shortcutsActions.deleteShortcut(shortcut.title))).flatMap { () -> Result<Any, LocalAgentActionError> in
                environment.withShortcuts { store -> Result<Any, LocalAgentActionError> in
                    store.delete(shortcut.id)
                    return .success(["deleted": shortcut.title])
                } ?? unavailable
            }
        }
    }

    static let runTimeout: TimeInterval = 120

    private func saveShortcut(_ params: [String: Any], rule: LocalAgentRule) -> Result<Any, LocalAgentActionError> {
        let unavailable: Result<Any, LocalAgentActionError> = .failure(.failed(L.shortcutsActions.unavailable))
        let title = (params["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let script = params["script"] as? String ?? ""
        let id = params["id"] as? String
        if id == nil && title.isEmpty {
            return .failure(.invalid(L.shortcutsActions.titleRequired))
        }
        if !script.isEmpty, let problem = AIShortcutScript.check(script, tools: LocalAgentCatalog.tools) {
            return .failure(.invalid(L.shortcutsActions.scriptProblem(problem.description, AIShortcutScript.reference)))
        }
        var shortcut: AIShortcut
        var existing: AIShortcut?
        if let id {
            guard let lookup = environment.withShortcuts({ $0.shortcut(id) }) else {
                return unavailable
            }
            guard let found = lookup else {
                return .failure(.invalid(L.shortcutsActions.shortcutNotFound(id)))
            }
            existing = found
            shortcut = found
            if !title.isEmpty {
                shortcut.title = title
            }
        } else {
            guard !script.isEmpty else {
                return .failure(.invalid(L.shortcutsActions.scriptRequired(AIShortcutScript.reference)))
            }
            shortcut = AIShortcut(title: title, script: script)
        }
        if !script.isEmpty {
            shortcut.script = script
        }
        if let icon = params["icon"] as? String {
            shortcut.icon = String(icon.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8))
            shortcut.iconFileId = nil
        }
        let show = params["show"] as? Bool ?? (params["chat"] != nil)
        let changesExisting = existing.map { $0.title != shortcut.title || $0.script != shortcut.script || $0.icon != shortcut.icon } ?? false
        let mustConfirm = changesExisting || show || (existing == nil && rule == .confirm)
        if mustConfirm {
            let confirmation = shortcutSaveConfirmation(existing: changesExisting ? existing : nil, saved: shortcut, show: show)
            if case let .failure(error) = confirmIfNeeded(.confirm, confirmation) {
                return .failure(error)
            }
            shortcut.needsReview = nil
        } else if existing == nil {
            shortcut.needsReview = true
        }
        let approved = shortcut
        return environment.withShortcuts { store -> Result<Any, LocalAgentActionError> in
            if let existing, store.shortcut(existing.id)?.script != existing.script {
                return .failure(.approvalChanged)
            }
            let saved = store.save(approved)
            if show {
                store.pin(saved.id)
            }
            return .success(["saved": self.shortcutJSON(saved, store: store, script: false), "note": store.isPinned(saved.id) ? L.shortcutsActions.savedPinned : L.shortcutsActions.savedLibrary])
        } ?? unavailable
    }

    private func pinShortcut(_ id: String, remove: Bool) -> Result<Any, LocalAgentActionError> {
        let unavailable: Result<Any, LocalAgentActionError> = .failure(.failed(L.shortcutsActions.unavailable))
        guard let lookup = environment.withShortcuts({ store in (store.shortcut(id), store.pinned.count, store.isPinned(id)) }) else {
            return unavailable
        }
        guard var shortcut = lookup.0 else {
            return .failure(.invalid(L.shortcutsActions.shortcutNotFound(id)))
        }
        if remove {
            return environment.withShortcuts { store -> Result<Any, LocalAgentActionError> in
                store.unpin(shortcut.id)
                return .success(["removed": true])
            } ?? unavailable
        }
        guard lookup.1 < AIShortcutStore.maxPinned || lookup.2 else {
            return .failure(.failed(L.shortcutsActions.pinnedLimit(AIShortcutStore.maxPinned)))
        }
        if !lookup.2 || shortcut.needsReview == true {
            let confirmation = LocalAgentConfirmation(title: L.localAgent.actionDispatcherParamsAgentRequest, text: L.shortcutsActions.pinConfirmation(shortcut.title, shortcut.script), actionTitle: L.localAgent.actionDispatcherParamsAllow)
            if case let .failure(error) = confirmIfNeeded(.confirm, confirmation) {
                return .failure(error)
            }
            shortcut.needsReview = nil
        }
        let approved = shortcut
        return environment.withShortcuts { store -> Result<Any, LocalAgentActionError> in
            guard store.shortcut(id)?.script == approved.script else {
                return .failure(.approvalChanged)
            }
            let saved = store.save(approved)
            store.pin(saved.id)
            return .success(["pinned": self.shortcutJSON(saved, store: store, script: false)])
        } ?? unavailable
    }

    private func shortcutSaveConfirmation(existing: AIShortcut?, saved: AIShortcut, show: Bool) -> LocalAgentConfirmation {
        let text: String
        if let existing {
            text = L.shortcutsActions.changeConfirmation("\(existing.displayIcon) \(existing.title)", existing.script, "\(saved.displayIcon) \(saved.title)", saved.script)
        } else if show {
            text = L.shortcutsActions.createPinnedConfirmation(saved.title, saved.script)
        } else {
            text = L.shortcutsActions.createConfirmation(saved.title, saved.script)
        }
        return LocalAgentConfirmation(title: L.localAgent.actionDispatcherParamsAgentRequest, text: text, actionTitle: L.localAgent.actionDispatcherParamsAllow)
    }

    private func runShortcut(_ params: [String: Any], rule: LocalAgentRule, permissions: LocalAgentPermissions) -> Result<Any, LocalAgentActionError> {
        guard let id = params["id"] as? String, !id.isEmpty else {
            return .failure(.invalid(L.shortcutsActions.idRequiredList))
        }
        let resolved: LocalAgentChat
        switch chat(params, permissions: permissions) {
        case let .success(chat):
            resolved = chat
        case let .failure(error):
            return .failure(error)
        }
        guard let peer = Int64(resolved.id) else {
            return .failure(.invalid(L.shortcutsActions.chatRequired))
        }
        guard let lookup = environment.withShortcuts({ $0.shortcut(id) }) else {
            return .failure(.failed(L.shortcutsActions.unavailable))
        }
        guard let shortcut = lookup else {
            return .failure(.invalid(L.shortcutsActions.shortcutNotFound(id)))
        }
        let confirmation = LocalAgentConfirmation(title: L.localAgent.actionDispatcherParamsAgentRequest, text: L.shortcutsActions.runConfirmation(shortcut.title, resolved.title, shortcut.script), actionTitle: L.localAgent.actionDispatcherParamsAllow)
        if case let .failure(error) = confirmIfNeeded(rule == .confirm || shortcut.needsReview == true ? .confirm : rule, confirmation) {
            return .failure(error)
        }
        let current = environment.withShortcuts { $0.shortcut(id) } ?? nil
        guard current?.script == shortcut.script else {
            return .failure(.approvalChanged)
        }
        if shortcut.needsReview == true {
            _ = environment.withShortcuts { store -> Void in
                var reviewed = shortcut
                reviewed.needsReview = nil
                store.save(reviewed)
            }
        }
        let started = Date()
        guard let outcome = environment.runShortcut(id, peer: peer, timeout: LocalAgentActionDispatcher.runTimeout) else {
            return .failure(.failed(L.shortcutsActions.unavailable))
        }
        let seconds = (Date().timeIntervalSince(started) * 10).rounded() / 10
        return outcome.flatMap { outcome -> Result<Any, LocalAgentActionError> in
            switch outcome {
            case .finished:
                return .success(["finished": true, "seconds": seconds, "note": L.shortcutsActions.resultNote])
            case .cancelled:
                return .success(["finished": false, "cancelled": true, "seconds": seconds])
            case let .failed(line, message):
                return .failure(.failed(L.shortcutsActions.stepFailed(line, message)))
            }
        }
    }

    private func listShortcuts(_ store: AIShortcutStore) -> Result<Any, LocalAgentActionError> {
        var result: [String: Any] = ["shortcuts": store.shortcuts.map { shortcutJSON($0, store: store, script: true) }]
        result["starters"] = store.starters.map { shortcutJSON($0, store: store, script: false) }
        result["shown"] = store.pinned.map(\.id)
        result["note"] = L.shortcutsActions.scriptGuide + AIShortcutScript.reference
        return .success(result)
    }

    private func shortcutJSON(_ shortcut: AIShortcut, store: AIShortcutStore, script: Bool) -> [String: Any] {
        var object: [String: Any] = ["id": shortcut.id, "title": shortcut.title, "icon": shortcut.displayIcon, "uses_ai": AIShortcutScript.usesAgent(shortcut.script), "shown": store.isPinned(shortcut.id)]
        if case let .success(lines) = AIShortcutScript.parse(shortcut.script) {
            object["steps"] = lines.count
        }
        if script {
            object["script"] = shortcut.script
        }
        return object
    }
}

extension TelegramAgentEnvironment {
    func showShortcutScreen(_ screen: String) -> Int? {
        guard AppActions.isRegistered(.localAgentShortcutScreen) else {
            return nil
        }
        return onMain {
            AppActions.perform(.localAgentShortcutScreen, context, screen)
        }
    }

    func runShortcut(_ id: String, peer: Int64, timeout: TimeInterval) -> Result<AIShortcutOutcome, LocalAgentActionError>? {
        guard AppActions.isRegistered(.localAgentRunShortcut) else {
            return nil
        }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<AIShortcutOutcome, LocalAgentActionError> = .failure(.failed(L.shortcutsActions.timeout))
        let lock = NSLock()
        self.onMainAsync { [context] in
            AppActions.perform(.localAgentRunShortcut, context, (id, peer, { outcome in
                lock.lock()
                result = outcome
                lock.unlock()
                semaphore.signal()
            }))
        }
        _ = waitForAgentOperation(semaphore, timeout: timeout)
        lock.lock()
        defer { lock.unlock() }
        return result
    }

    func withShortcuts<T>(_ body: (AIShortcutStore) -> T) -> T? {
        guard AppActions.isRegistered(.localAgentShortcuts) else {
            return nil
        }
        return onMain {
            guard let library = AppActions.perform(.localAgentShortcuts, context) ?? nil else {
                return nil
            }
            let result = body(library.store)
            library.changed()
            return result
        }
    }
}
