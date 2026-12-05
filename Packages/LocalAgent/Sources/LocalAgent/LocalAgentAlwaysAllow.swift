import Foundation

public struct LocalAgentAlwaysRule: Equatable {
    public static let limit = 200
    public static let titleLimit = 128

    public let action: String
    public let chat: String?
    public let title: String?

    public init(action: String, chat: String? = nil, title: String? = nil) {
        self.action = action
        self.chat = chat
        self.title = title.map { String($0.prefix(LocalAgentAlwaysRule.titleLimit)) }
    }

    public init?(fields: [String: String]) {
        guard let action = fields["action"], LocalAgentAlwaysRule.isActionName(action) else {
            return nil
        }
        let chat = fields["chat"]
        if let chat, !LocalAgentAlwaysRule.isChatId(chat) {
            return nil
        }
        self.init(action: action, chat: chat, title: fields["title"])
    }

    public var fields: [String: String] {
        var fields = ["action": action]
        if let chat {
            fields["chat"] = chat
        }
        if let title {
            fields["title"] = title
        }
        return fields
    }

    public func matches(_ action: String, chat: String?) -> Bool {
        return self.action == action && (self.chat == nil || self.chat == chat)
    }

    public func sameScope(_ other: LocalAgentAlwaysRule) -> Bool {
        return action == other.action && chat == other.chat
    }

    static func isActionName(_ value: String) -> Bool {
        return (1 ... 64).contains(value.count) && value.unicodeScalars.allSatisfy { ("a" ... "z").contains($0) || ("0" ... "9").contains($0) || $0 == "_" }
    }

    static func isChatId(_ value: String) -> Bool {
        let digits = value.hasPrefix("-") ? value.dropFirst() : Substring(value)
        return (1 ... 24).contains(digits.count) && digits.unicodeScalars.allSatisfy { ("0" ... "9").contains($0) }
    }
}

public enum LocalAgentOneTime: String, Codable, Equatable {
    case outsideContent
    case lockdown
    case money
    case agentAsks

    public var text: String {
        switch self {
        case .outsideContent:
            return L.localAgent.alwaysAllowOnceOutside
        case .lockdown:
            return L.localAgent.alwaysAllowOnceLockdown
        case .money:
            return L.localAgent.alwaysAllowOnceMoney
        case .agentAsks:
            return L.localAgent.alwaysAllowOnceAgent
        }
    }
}

public struct LocalAgentAlwaysStored: Codable, Equatable {
    public var label: String
    public var action: String?
    public var chat: String?
    public var title: String?
    public var savedMessages: Bool?
    public var host: Bool?
    public var once: LocalAgentOneTime?
    public var reset: LocalAgentPermissionsReset?

    public init(_ offer: LocalAgentAlwaysOffer) {
        self.label = offer.label
        switch offer.scope {
        case let .rule(rule):
            self.action = rule.action
            self.chat = rule.chat
            self.title = rule.title
        case .savedMessages:
            self.savedMessages = true
        case .host:
            self.host = true
        }
    }

    public init(once: LocalAgentOneTime) {
        self.label = ""
        self.once = once
    }

    public init(reset: LocalAgentPermissionsReset) {
        self.label = ""
        self.reset = reset
    }

    public var offer: LocalAgentAlwaysOffer? {
        guard once == nil, !label.isEmpty else {
            return nil
        }
        if savedMessages == true {
            return LocalAgentAlwaysOffer(scope: .savedMessages, label: label)
        }
        if host == true {
            return LocalAgentAlwaysOffer(scope: .host, label: label)
        }
        guard let action, let rule = LocalAgentAlwaysRule(fields: ["action": action, "chat": chat, "title": title].compactMapValues { $0 }) else {
            return nil
        }
        return LocalAgentAlwaysOffer(scope: .rule(rule), label: label)
    }

    public static func of(_ confirmation: LocalAgentConfirmation) -> LocalAgentAlwaysStored? {
        var stored: LocalAgentAlwaysStored?
        if let offer = confirmation.always {
            stored = LocalAgentAlwaysStored(offer)
        } else if let once = confirmation.oneTime {
            stored = LocalAgentAlwaysStored(once: once)
        } else if let reset = confirmation.reset {
            stored = LocalAgentAlwaysStored(reset: reset)
        }
        stored?.reset = confirmation.reset
        return stored
    }
}

public final class LocalAgentAlwaysOffer: Equatable {
    public enum Scope: Equatable {
        case rule(LocalAgentAlwaysRule)
        case savedMessages
        case host
    }

    public static let labelLimit = 64

    public let scope: Scope
    public let label: String
    private let lock = NSLock()
    private var chosen = false

    public init(scope: Scope, label: String) {
        self.scope = scope
        self.label = String(label.prefix(LocalAgentAlwaysOffer.labelLimit))
    }

    public var isChosen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return chosen
    }

    public func choose(store: LocalAgentAlwaysAllow = .shared) {
        lock.lock()
        let first = !chosen
        chosen = true
        lock.unlock()
        if first {
            store.grant(scope)
        }
    }

    public static func == (lhs: LocalAgentAlwaysOffer, rhs: LocalAgentAlwaysOffer) -> Bool {
        return lhs.scope == rhs.scope && lhs.label == rhs.label
    }
}

public final class LocalAgentAlwaysAllow {
    public static var shared = LocalAgentAlwaysAllow()
    public static let window: TimeInterval = 120

    private struct Grant {
        let scope: LocalAgentAlwaysOffer.Scope
        let id: Int
        var storedAt: Date?
    }

    private let lock = NSLock()
    private var grants: [Grant] = []
    private var nextId = 0
    private let queue: DispatchQueue?
    private let now: () -> Date
    private let save: (LocalAgentAlwaysOffer.Scope) -> LocalAgentPermissions?

    public init(queue: DispatchQueue? = DispatchQueue(label: "local-agent.always-allow", qos: .userInitiated), now: @escaping () -> Date = Date.init, save: @escaping (LocalAgentAlwaysOffer.Scope) -> LocalAgentPermissions? = LocalAgentAlwaysAllow.saveInDictator) {
        self.queue = queue
        self.now = now
        self.save = save
    }

    public static func saveInDictator(_ scope: LocalAgentAlwaysOffer.Scope) -> LocalAgentPermissions? {
        guard case let .success(policy) = LocalAgentClient().alwaysAllow(scope) else {
            return nil
        }
        LocalAgentPolicySource.shared.note(policy)
        return policy
    }

    public func grant(_ scope: LocalAgentAlwaysOffer.Scope) {
        guard scope != .host else {
            return
        }
        lock.lock()
        let id = nextId
        nextId += 1
        grants.append(Grant(scope: scope, id: id, storedAt: nil))
        lock.unlock()
        let work = { [weak self] in
            guard let self else { return }
            let saved = self.save(scope)
            self.lock.lock()
            if saved != nil {
                if let index = self.grants.firstIndex(where: { $0.id == id }) {
                    self.grants[index].storedAt = self.now()
                }
            } else {
                self.grants.removeAll { $0.id == id }
            }
            self.lock.unlock()
        }
        if let queue {
            queue.async(execute: work)
        } else {
            work()
        }
    }

    public func applied(to permissions: LocalAgentPermissions) -> LocalAgentPermissions {
        let moment = now()
        lock.lock()
        grants.removeAll { grant in grant.storedAt.map { moment.timeIntervalSince($0) > LocalAgentAlwaysAllow.window } ?? false }
        let live = grants.map(\.scope)
        lock.unlock()
        guard !live.isEmpty, permissions.enabled else {
            return permissions
        }
        var result = permissions
        for scope in live {
            switch scope {
            case let .rule(rule):
                if LocalAgentPermissions.mayAlwaysAllow(rule.action), !result.alwaysAllow.contains(where: { $0.sameScope(rule) }) {
                    result.alwaysAllow.append(rule)
                }
            case .savedMessages:
                if result.savedMessages == .confirm {
                    result.savedMessages = .allow
                }
            case .host:
                break
            }
        }
        return result
    }

    public func reset() {
        lock.lock()
        grants = []
        lock.unlock()
    }
}
