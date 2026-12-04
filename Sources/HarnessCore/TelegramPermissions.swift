import CryptoKit
import Foundation

public struct TelegramAlwaysRule: Equatable {
    public static let limit = 200

    public let action: String
    public let chat: String?
    public let title: String?

    public init?(action: String, chat: String?, title: String?) {
        guard TelegramPermissions.defaultActions[action] != nil else {
            return nil
        }
        if let chat {
            let digits = chat.hasPrefix("-") ? chat.dropFirst() : Substring(chat)
            guard (1 ... 24).contains(digits.count), digits.unicodeScalars.allSatisfy({ ("0" ... "9").contains($0) }) else {
                return nil
            }
        }
        self.action = action
        self.chat = chat
        let shown = title.map { String($0.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(128)) }
        self.title = shown?.isEmpty == false ? shown : nil
    }

    public init?(_ object: [String: Any]) {
        guard let action = object["action"] as? String else {
            return nil
        }
        self.init(action: action, chat: object["chat"] as? String, title: object["title"] as? String)
    }

    public var json: [String: String] {
        var object = ["action": action]
        if let chat {
            object["chat"] = chat
        }
        if let title {
            object["title"] = title
        }
        return object
    }

    public func sameScope(_ other: TelegramAlwaysRule) -> Bool {
        return action == other.action && chat == other.chat
    }

    public var label: String {
        let name = action.replacingOccurrences(of: "_", with: " ")
        guard let chat else {
            return name
        }
        return name + " · " + (title ?? chat)
    }
}

public struct TelegramPermissions: Equatable {
    public static let rules: Set<String> = ["allow", "confirm", "deny"]
    public static let defaultActions: [String: String] = TelegramCatalog.defaultRules
    public static let version = 2

    public var enabled = true
    public var fullAccess = false
    public var actions = TelegramPermissions.defaultActions
    public var blockedChats: [String] = []
    public var maxMessages = 30
    public var savedMessages = "confirm"
    public var alwaysAllow: [TelegramAlwaysRule] = []

    public init() {
    }

    public static func rule(_ value: String?) -> String? {
        switch value {
        case nil:
            return nil
        case "ask"?:
            return "confirm"
        case "never"?:
            return "deny"
        case let value?:
            return rules.contains(value) ? value : "deny"
        }
    }

    public static func alwaysRules(_ value: Any?) -> [TelegramAlwaysRule] {
        var result: [TelegramAlwaysRule] = []
        for rule in (value as? [[String: Any]] ?? []).compactMap(TelegramAlwaysRule.init) where !result.contains(where: { $0.sameScope(rule) }) {
            result.append(rule)
        }
        return Array(result.suffix(TelegramAlwaysRule.limit))
    }

    public mutating func rememberAlways(_ rule: TelegramAlwaysRule) {
        alwaysAllow.removeAll { $0.sameScope(rule) }
        alwaysAllow.append(rule)
        alwaysAllow = Array(alwaysAllow.suffix(TelegramAlwaysRule.limit))
    }

    public mutating func forgetAlways(action: String, chat: String?) {
        alwaysAllow.removeAll { $0.action == action && $0.chat == chat }
    }

    public static func load(from url: URL) throws -> TelegramPermissions {
        let permissions = try loadUnsealed(from: url)
        guard let seal = StateSeal.current else {
            return permissions
        }
        return seal.resolve(permissions, at: url) { try? $0.save(to: url) }
    }

    public static func loadUnsealed(from url: URL) throws -> TelegramPermissions {
        var permissions = TelegramPermissions()
        guard let data = try? Data(contentsOf: url) else {
            return permissions
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HarnessError.invalidArgument("\(url.path) is not a JSON object")
        }
        permissions.enabled = object["enabled"] as? Bool ?? true
        permissions.fullAccess = object["fullAccess"] as? Bool == true && (object["version"] as? Int ?? 1) >= TelegramPermissions.version
        for (action, rule) in object["actions"] as? [String: String] ?? [:] {
            permissions.actions[action] = rule
        }
        permissions.blockedChats = object["blockedChats"] as? [String] ?? []
        permissions.maxMessages = object["maxMessages"] as? Int ?? 30
        permissions.savedMessages = rule(object["savedMessages"] as? String) ?? "confirm"
        permissions.alwaysAllow = alwaysRules(object["alwaysAllow"])
        return permissions
    }

    public var json: [String: Any] {
        ["version": TelegramPermissions.version, "enabled": enabled, "fullAccess": fullAccess, "actions": actions, "blockedChats": blockedChats, "maxMessages": maxMessages, "savedMessages": savedMessages, "alwaysAllow": alwaysAllow.map(\.json)]
    }

    public static var reset: StateSealReset? {
        return StateSeal.current?.reset(for: sealName)
    }

    public var fileJSON: [String: Any] {
        var object = json
        if let reset = TelegramPermissions.reset {
            object["reset"] = reset.fileObject
        }
        return object
    }

    public static func rejectedURL(nextTo url: URL, _ reset: StateSealReset?) -> URL? {
        guard let name = reset?.rejected, name.hasPrefix(url.deletingPathExtension().lastPathComponent + ".rejected-"), name.hasSuffix(".json") else {
            return nil
        }
        return url.deletingLastPathComponent().appendingPathComponent(name)
    }

    public struct Grant: Equatable {
        public let key: String
        public let from: String
        public let to: String
    }

    public func grants(to restored: TelegramPermissions) -> [Grant] {
        var result: [Grant] = []
        func note(_ key: String, _ from: String, _ to: String) {
            if from != to {
                result.append(Grant(key: key, from: from, to: to))
            }
        }
        note("enabled", enabled ? "on" : "off", restored.enabled ? "on" : "off")
        note("fullAccess", fullAccess ? "on" : "off", restored.fullAccess ? "on" : "off")
        for action in Set(actions.keys).union(restored.actions.keys).sorted() {
            note("action." + action, actions[action] ?? "deny", restored.actions[action] ?? "deny")
        }
        note("savedMessages", savedMessages, restored.savedMessages)
        note("maxMessages", String(maxMessages), String(restored.maxMessages))
        let blocked = Set(blockedChats.map { $0.lowercased() })
        let restoredBlocked = Set(restored.blockedChats.map { $0.lowercased() })
        for chat in blocked.subtracting(restoredBlocked).sorted() {
            result.append(Grant(key: "unblock." + chat, from: "blocked", to: "open"))
        }
        for chat in restoredBlocked.subtracting(blocked).sorted() {
            result.append(Grant(key: "block." + chat, from: "open", to: "blocked"))
        }
        for rule in restored.alwaysAllow where !alwaysAllow.contains(where: { $0.sameScope(rule) }) {
            result.append(Grant(key: "always." + rule.label, from: "", to: "allow"))
        }
        for rule in alwaysAllow where !restored.alwaysAllow.contains(where: { $0.sameScope(rule) }) {
            result.append(Grant(key: "forget." + rule.label, from: "allow", to: ""))
        }
        return result
    }

    public static func policyVersion(from url: URL) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: policy(from: url), options: [.sortedKeys])) ?? Data()
        return SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public static func policy(from url: URL) -> [String: Any] {
        guard let permissions = try? load(from: url) else {
            return ["enabled": false]
        }
        return permissions.fileJSON
    }

    public func save(to url: URL, mirror: URL? = nil) throws {
        let data = try JSONSerialization.data(withJSONObject: fileJSON, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
        chmod(url.path, 0o600)
        StateSeal.current?.didWrite(self, at: url)
        if let mirror {
            TelegramPermissions.write(data, to: mirror)
        }
    }

    @discardableResult
    public static func mirror(from url: URL, to mirror: URL?) -> Bool {
        guard let mirror, let permissions = try? load(from: url), let data = try? JSONSerialization.data(withJSONObject: permissions.fileJSON, options: [.prettyPrinted, .sortedKeys]) else {
            return false
        }
        return write(data, to: mirror)
    }

    @discardableResult
    private static func write(_ data: Data, to url: URL) -> Bool {
        if (try? Data(contentsOf: url)) == data {
            return true
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
            return true
        } catch {
            return false
        }
    }

    private static let changeLock = NSLock()

    @discardableResult
    public static func change(at url: URL, mirror: URL? = nil, _ body: (inout TelegramPermissions) throws -> Void) throws -> TelegramPermissions {
        try StateSeal.refuseWhileLocked(url)
        changeLock.lock()
        defer { changeLock.unlock() }
        var permissions = try load(from: url)
        try body(&permissions)
        try permissions.save(to: url, mirror: mirror)
        return permissions
    }

    public mutating func apply(_ arguments: [String]) throws {
        switch arguments.first {
        case "set":
            guard arguments.count == 3, TelegramPermissions.defaultActions[arguments[1]] != nil, TelegramPermissions.rules.contains(arguments[2]) else {
                throw HarnessError.invalidArgument("usage: permissions set <\(TelegramPermissions.defaultActions.keys.sorted().joined(separator: "|"))> <allow|confirm|deny>")
            }
            actions[arguments[1]] = arguments[2]
        case "block", "unblock":
            guard arguments.count == 2 else {
                throw HarnessError.invalidArgument("usage: permissions \(arguments[0]) <chat id or @username>")
            }
            let chat = arguments[1].lowercased()
            blockedChats.removeAll { $0.lowercased() == chat }
            if arguments[0] == "block" {
                blockedChats.append(chat)
            }
        case "full-access":
            guard arguments.count == 2, ["on", "off"].contains(arguments[1]) else {
                throw HarnessError.invalidArgument("usage: permissions full-access on|off")
            }
            fullAccess = arguments[1] == "on"
        case "enable":
            enabled = true
        case "disable":
            enabled = false
        case "max-messages":
            guard arguments.count == 2, let value = Int(arguments[1]), (1 ... 100).contains(value) else {
                throw HarnessError.invalidArgument("usage: permissions max-messages <1-100>")
            }
            maxMessages = value
        case "saved-messages":
            guard arguments.count == 2, ["allow", "confirm", "deny", "ask", "never"].contains(arguments[1]), let value = TelegramPermissions.rule(arguments[1]) else {
                throw HarnessError.invalidArgument("usage: permissions saved-messages <allow|confirm|deny>")
            }
            savedMessages = value
        case "forget":
            guard (2 ... 3).contains(arguments.count) else {
                throw HarnessError.invalidArgument("usage: permissions forget <action> [chat id]")
            }
            forgetAlways(action: arguments[1], chat: arguments.count == 3 ? arguments[2] : nil)
        case "reset":
            self = TelegramPermissions()
        default:
            throw HarnessError.invalidArgument("usage: permissions show|set|full-access|block|unblock|enable|disable|max-messages|saved-messages|forget|reset")
        }
    }

    public static let fullAccessSummary = "on (what you ask for runs without asking, sending included; deleting, editing, blocking, leaving chats, privacy and admin changes and starting a live location share still ask, and so does anything a hook or an automation writes)"

    public var summary: String {
        var lines = ["Telegram actions for the agent: \(enabled ? "enabled" : "disabled")"]
        lines.append("Full access: \(fullAccess ? TelegramPermissions.fullAccessSummary : "off (rules below)")")
        for action in fullAccess ? [] : actions.keys.sorted() {
            lines.append("  \(action.padding(toLength: 17, withPad: " ", startingAt: 0)) \(actions[action] ?? "deny")")
        }
        lines.append("Blocked chats: \(blockedChats.isEmpty ? "none" : blockedChats.joined(separator: ", "))")
        lines.append("Saved Messages (read, search, forward out): \(savedMessages)")
        lines.append("Always allowed: \(alwaysAllow.isEmpty ? "none" : alwaysAllow.map(\.label).joined(separator: ", "))")
        lines.append("Always protected: secret chats, Telegram service notifications (777000)")
        lines.append("Max messages per read: \(maxMessages)")
        return lines.joined(separator: "\n")
    }
}
