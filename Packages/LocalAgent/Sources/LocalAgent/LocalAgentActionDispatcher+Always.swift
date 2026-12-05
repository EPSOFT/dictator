import Foundation
import LockdownMode

final class LocalAgentCallScope {
    let action: String
    let params: [String: Any]
    let permissions: LocalAgentPermissions
    var outsideContent = false
    var savedMessagesCleared = false
    private var resolved: LocalAgentChat??

    init(action: String, params: [String: Any], permissions: LocalAgentPermissions) {
        self.action = action
        self.params = params
        self.permissions = permissions
    }

    func chat(_ resolve: (String) -> LocalAgentChat?) -> LocalAgentChat? {
        if let resolved {
            return resolved
        }
        let found = LocalAgentActionDispatcher.alwaysChatKey(action, params).flatMap { key in
            (LocalAgentActionDispatcher.string(params[key]) ?? (params[key] as? NSNumber)?.stringValue).flatMap { $0.count <= 128 ? resolve($0) : nil }
        }
        resolved = .some(found)
        return found
    }
}

extension LocalAgentActionDispatcher {
    static let sendingActions: Set<String> = ["send_message", "send_file", "send_poll", "send_location", "send_sticker", "send_custom_emoji", "send_dice", "send_contact", "send_checklist", "send_quick_reply", "send_inline_result", "qr_code"]

    static let savedMessagesReaders: Set<String> = ["read_messages", "get_messages", "message_context", "read_comments", "transcribe_voice", "summarize_message", "search_messages", "message_counts", "list_topics", "translate", "download_media", "start_download", "reveal_download", "save_media", "open_chat", "select_messages", "open_media", "recognize_text", "show_chat_search", "export_chat", "export_chat_html", "scheduled_messages", "poll_voters", "reaction_list", "live_locations", "widget_read", "widget_click", "widget_keys", "widget_script"]

    static func readsSavedMessages(_ action: String, key: String) -> Bool {
        if action == "forward_messages" {
            return key == "from_chat"
        }
        return key == "chat" && savedMessagesReaders.contains(action)
    }

    static func alwaysChatKey(_ action: String, _ params: [String: Any]) -> String? {
        if let key = postingActions[action] ?? chatActions[action] {
            return key
        }
        return params["chat"] != nil ? "chat" : nil
    }

    func alwaysChat(_ scope: LocalAgentCallScope) -> LocalAgentChat? {
        return scope.chat { environment.resolveChat($0) }
    }

    func alwaysRule(for action: String, permissions: LocalAgentPermissions, scope: LocalAgentCallScope) -> LocalAgentRule {
        let chat = permissions.hasChatAlways(action) ? alwaysChat(scope)?.id : nil
        return permissions.rule(for: action, chat: chat)
    }

    func isLockdownAsking(_ confirmation: LocalAgentConfirmation, scope: LocalAgentCallScope) -> Bool {
        return scope.permissions.isLockdown || [lockdownCategory, confirmation.lockdownCategory].compactMap { $0 }.contains {
            LockdownMode.effectiveRule(for: $0, scope: .extended) != .allow
        }
    }

    func oneTimeReason(_ confirmation: LocalAgentConfirmation, scope: LocalAgentCallScope) -> LocalAgentOneTime? {
        if isLockdownAsking(confirmation, scope: scope) {
            return .lockdown
        }
        if scope.outsideContent || confirmation.oneTime == .outsideContent {
            return .outsideContent
        }
        if confirmation.oneTime == .money {
            return .money
        }
        if scope.permissions.writeCap != nil, LocalAgentPermissions.isWrite(scope.action) {
            return fromHook ? .outsideContent : .agentAsks
        }
        return nil
    }

    func alwaysOffer(_ scope: LocalAgentCallScope) -> LocalAgentAlwaysOffer? {
        let action = scope.action
        guard LocalAgentPermissions.mayAlwaysAllow(action) else {
            return nil
        }
        let chat = LocalAgentActionDispatcher.alwaysChatKey(action, scope.params) == nil ? nil : alwaysChat(scope)
        let rule = LocalAgentAlwaysRule(action: action, chat: chat?.id, title: chat?.title)
        return LocalAgentAlwaysOffer(scope: .rule(rule), label: LocalAgentActionDispatcher.alwaysLabel(action, chat: chat))
    }

    static func alwaysLabel(_ action: String, chat: LocalAgentChat?) -> String {
        guard let chat else {
            return L.localAgent.alwaysAllowAction
        }
        if action == "forward_messages" {
            return L.localAgent.alwaysAllowForwarding(chat.title)
        }
        if sendingActions.contains(action) {
            return L.localAgent.alwaysAllowSending(chat.title)
        }
        return L.localAgent.alwaysAllowInChat(chat.title)
    }

    func preparedForAlways(_ confirmation: LocalAgentConfirmation) -> (skip: Bool, confirmation: LocalAgentConfirmation) {
        guard let scope = callScope else {
            return (false, confirmation)
        }
        var confirmation = confirmation
        confirmation.reset = confirmation.reset ?? scope.permissions.resetCause(for: scope.action)
        let reason = oneTimeReason(confirmation, scope: scope)
        if reason == .lockdown {
            confirmation.oneTime = .lockdown
            confirmation.always = nil
            return (false, confirmation)
        }
        if confirmation.always != nil {
            return (false, confirmation)
        }
        if let reason {
            confirmation.oneTime = reason
            return (false, confirmation)
        }
        let chat = scope.permissions.hasChatAlways(scope.action) ? alwaysChat(scope)?.id : nil
        if scope.permissions.allowsAlways(scope.action, chat: chat) {
            return (true, confirmation)
        }
        confirmation.always = alwaysOffer(scope)
        return (false, confirmation)
    }

    func savedMessagesGate(_ chat: LocalAgentChat, key: String, permissions: LocalAgentPermissions) -> Result<Void, LocalAgentActionError> {
        guard chat.kind == .saved, let scope = callScope, LocalAgentActionDispatcher.readsSavedMessages(scope.action, key: key), !scope.savedMessagesCleared else {
            return .success(())
        }
        switch permissions.savedMessages {
        case .allow:
            return .success(())
        case .deny:
            return .failure(.notAllowed(LocalAgentActionDispatcher.savedMessagesSubject))
        case .confirm:
            if scope.params["_quiet"] as? Bool == true {
                return .failure(.wouldAsk)
            }
            var confirmation = LocalAgentConfirmation(title: L.localAgent.savedMessagesTitle, text: L.localAgent.savedMessagesText, actionTitle: L.localAgent.actionsAllow)
            confirmation.always = LocalAgentAlwaysOffer(scope: .savedMessages, label: L.localAgent.alwaysAllowSavedMessages)
            let result = confirmIfNeeded(.confirm, confirmation)
            if case .success = result {
                scope.savedMessagesCleared = true
            }
            return result
        }
    }

    static let savedMessagesSubject = "reading Saved Messages"

    static func savedMessagesSearchNote(_ rule: LocalAgentRule) -> String {
        return rule == .deny ? "Saved Messages were left out: the user closed them to the agent." : "Saved Messages were left out. To search them, call search_messages with chat \"me\"; Telegram asks the user first."
    }
}

final class LocalAgentSavedHits {
    private let lock = NSLock()
    private var found = false

    func note() {
        lock.lock()
        found = true
        lock.unlock()
    }

    var seen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return found
    }
}
