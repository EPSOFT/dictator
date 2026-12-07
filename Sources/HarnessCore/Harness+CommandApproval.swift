import Foundation

extension Harness {
    func commandApproval(key: String?, _ approval: AgentApproval) -> String {
        let session = key.map { tasks?.guardSession(forRunKey: $0) ?? $0 }
        let chat = session.map { tasks?.deliveryChat(forSession: $0) ?? $0 }
        if let chat, EvalChats.contains(chat) {
            return "deny"
        }
        if InjectionGuard.triggeredByOthers(session) {
            journal.log("guard", "declined a command approval in \(session ?? "?"): that conversation was started by an incoming message, so only the user's own chats may ask to run commands")
            return "deny"
        }
        let title = CoreL10n.tr("agentApproval.title")
        let text = CoreL10n.tr("agentApproval.text", CoreL10n.argument(approval.command), CoreL10n.argument(approval.description))
        journal.log("agent", "chat \(chat ?? "?"): the agent asks to run a command that needs approval; asking the user")
        if let session, let handled = telegramBot?.askInPlace(session: session, title: title, text: text) {
            return handled == true ? "once" : "deny"
        }
        let always = approval.alwaysChoice != nil && !isLockdown ? CoreL10n.tr("telegramBotConfirm.always.allow") : nil
        let answer = broker.approve(title: title, text: text, account: chat, always: always)
        if answer == .unavailable {
            return confirmMacScript(MacConfirmation(script: "agent-command", title: title, text: text, remembers: false)) ? "once" : "deny"
        }
        return isLockdown && answer == .alwaysAllowed ? "once" : approval.choice(for: answer)
    }
}
