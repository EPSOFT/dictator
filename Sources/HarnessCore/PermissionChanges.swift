import Foundation

extension TelegramPermissions {
    public func loosenings(to new: TelegramPermissions) -> [String] {
        var changes: [String] = []
        if !enabled, new.enabled {
            changes.append("turn Telegram actions on")
        }
        if !fullAccess, new.fullAccess {
            changes.append("turn Full Access on")
        }
        for (action, rule) in new.actions.sorted(by: { $0.key < $1.key }) where HarnessToolHandler.loosens(from: actions[action] ?? "deny", to: rule) {
            changes.append("\(action): \(actions[action] ?? "deny") → \(rule)")
        }
        let blocked = Set(new.blockedChats.map { $0.lowercased() })
        for chat in blockedChats where !blocked.contains(chat.lowercased()) {
            changes.append("unblock \(chat)")
        }
        if new.maxMessages > maxMessages {
            changes.append("read up to \(new.maxMessages) messages at a time")
        }
        if HarnessToolHandler.loosens(from: savedMessages, to: new.savedMessages) {
            changes.append("Saved Messages: \(savedMessages) → \(new.savedMessages)")
        }
        for rule in new.alwaysAllow where !alwaysAllow.contains(where: { $0.sameScope(rule) }) {
            changes.append("always allow \(rule.label)")
        }
        return changes
    }
}

extension MacPermissions {
    public func loosenings(to new: MacPermissions) -> [String] {
        var changes: [String] = []
        if !enabled, new.enabled {
            changes.append("turn Mac scripts on")
        }
        for (script, rule) in new.scripts.sorted(by: { $0.key < $1.key }) where HarnessToolHandler.loosens(from: scripts[script] ?? "deny", to: rule) {
            changes.append("\(script): \(scripts[script] ?? "deny") → \(rule)")
        }
        return changes
    }
}

public enum PermissionTarget: String {
    case telegram
    case mac
}

public struct PermissionFiles {
    public let telegram: URL
    public let telegramMirror: URL?
    public let mac: URL

    public init(telegram: URL, telegramMirror: URL?, mac: URL) {
        self.telegram = telegram
        self.telegramMirror = telegramMirror
        self.mac = mac
    }

    public func preview(_ target: PermissionTarget, _ arguments: [String]) throws -> (loosenings: [String], summary: String) {
        switch target {
        case .telegram:
            let current = try TelegramPermissions.load(from: telegram)
            var changed = current
            try changed.apply(arguments)
            return (current.loosenings(to: changed), changed.summary)
        case .mac:
            let current = try MacPermissions.load(from: mac)
            var changed = current
            try changed.apply(arguments)
            return (current.loosenings(to: changed), changed.summary)
        }
    }

    @discardableResult
    public func apply(_ target: PermissionTarget, _ arguments: [String]) throws -> String {
        switch target {
        case .telegram:
            return try TelegramPermissions.change(at: telegram, mirror: telegramMirror) { try $0.apply(arguments) }.summary
        case .mac:
            return try MacPermissions.change(at: mac) { try $0.apply(arguments) }.summary
        }
    }

    public func applyApproved(_ target: PermissionTarget, _ arguments: [String], confirm: (MacConfirmation) -> Bool) -> (Int, [String: Any]) {
        let changes: [String]
        do {
            changes = try preview(target, arguments).loosenings
        } catch {
            return (400, ["error": "\(error)"])
        }
        if !changes.isEmpty {
            let title = target == .telegram ? "Loosen the agent's Telegram rules?" : "Loosen the agent's Mac script rules?" //TODOLANG
            let text = "The command line asks to " + changes.joined(separator: "; ") + "." //TODOLANG
            guard confirm(MacConfirmation(script: "harness", title: title, text: text)) else {
                return (403, ["error": "declined on the Mac", "changes": changes])
            }
        }
        do {
            let summary = try apply(target, arguments)
            return (200, ["ok": true, "summary": summary, "approved": changes])
        } catch {
            return (400, ["error": "\(error)"])
        }
    }
}

public enum PermissionsCommandLine {
    public enum Outcome: Equatable {
        case done(String)
        case refused(String)
    }

    public static let path = "/v1/permissions/apply"

    public static func run(_ target: PermissionTarget, _ arguments: [String], files: PermissionFiles, send: ([String: Any]) -> (Int, [String: Any])?) throws -> Outcome {
        guard let action = arguments.first, action != "show" else {
            return .done(target == .telegram ? try TelegramPermissions.load(from: files.telegram).summary : try MacPermissions.load(from: files.mac).summary)
        }
        let loosenings = try files.preview(target, arguments).loosenings
        if let (status, body) = send(["target": target.rawValue, "arguments": arguments]) {
            if status == 200 {
                return .done(body["summary"] as? String ?? "")
            }
            return .refused(body["error"] as? String ?? "Dictator answered \(status)")
        }
        guard loosenings.isEmpty else {
            return .refused("This loosens what the agent may do (\(loosenings.joined(separator: "; "))). Open Dictator and run this again so you can approve it on the Mac, or change it in Dictator's Permissions page.")
        }
        return .done(try files.apply(target, arguments))
    }
}

public enum AlwaysAllowRequest {
    public static let path = "/v1/permissions/always"

    public enum Change: Equatable {
        case rule(TelegramAlwaysRule)
        case savedMessages
    }

    public static func parse(_ object: [String: Any]) -> Change? {
        if object["savedMessages"] as? String == "allow" {
            return .savedMessages
        }
        guard let action = object["action"] as? String, let rule = TelegramAlwaysRule(action: action, chat: object["chat"] as? String, title: object["title"] as? String) else {
            return nil
        }
        return .rule(rule)
    }

    public static func apply(_ change: Change, to permissions: inout TelegramPermissions) {
        switch change {
        case let .rule(rule):
            permissions.rememberAlways(rule)
        case .savedMessages:
            if permissions.savedMessages == "confirm" {
                permissions.savedMessages = "allow"
            }
        }
    }

    public static func handle(_ object: [String: Any], fromTelegram: Bool, lockdown: Bool, files: PermissionFiles?, journal: Journal?) -> (Int, [String: Any]) {
        guard fromTelegram else {
            return (403, ["error": "only Telegram stores an Always allow the user chose"])
        }
        guard !lockdown else {
            return (409, ["error": "Lockdown Mode is on, so Dictator keeps asking"])
        }
        guard let change = parse(object) else {
            return (400, ["error": "expected {\"action\", \"chat\"?, \"title\"?} or {\"savedMessages\": \"allow\"}"])
        }
        guard let files else {
            return (404, ["error": "permissions can't be changed in this mode"])
        }
        do {
            try TelegramPermissions.change(at: files.telegram, mirror: files.telegramMirror) { apply(change, to: &$0) }
        } catch {
            return (500, ["error": "\(error)"])
        }
        switch change {
        case let .rule(rule):
            journal?.log("permissions", "Telegram: the user chose Always allow for \(rule.action)\(rule.chat.map { " in \($0)" } ?? "")")
        case .savedMessages:
            journal?.log("permissions", "Telegram: the user chose Always allow for reading Saved Messages")
        }
        return (200, ["ok": true, "permissions": TelegramPermissions.policy(from: files.telegram), "version": TelegramPermissions.policyVersion(from: files.telegram)])
    }
}

extension ClientServer {
    func handlePermissionChange(_ request: HTTPRequest, writer: SocketWriter) -> Bool {
        if request.method == "POST", request.path == AlwaysAllowRequest.path {
            let object = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            let (status, body) = AlwaysAllowRequest.handle(object, fromTelegram: hooks.isTelegramApp(writer.peer), lockdown: hooks.lockdown(), files: hooks.permissionFiles(), journal: journal)
            writer.respondJSON(status: status, body)
            if status == 200 {
                hooks.permissionsChanged()
            }
            return true
        }
        guard request.method == "POST", request.path == PermissionsCommandLine.path else {
            return false
        }
        guard let object = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
              let target = (object["target"] as? String).flatMap(PermissionTarget.init(rawValue:)),
              let arguments = object["arguments"] as? [String], !arguments.isEmpty else {
            writer.respondJSON(status: 400, ["error": "expected {\"target\": \"telegram\"|\"mac\", \"arguments\": [...]}"])
            return true
        }
        guard let files = hooks.permissionFiles() else {
            writer.respondJSON(status: 404, ["error": "permissions can't be changed in this mode"])
            return true
        }
        let (status, body) = files.applyApproved(target, arguments, confirm: hooks.confirm)
        journal.log("client", "permissions \(target.rawValue) \(arguments.first ?? ""): \(status)")
        writer.respondJSON(status: status, body)
        return true
    }
}

extension HarnessConfig {
    public static func loosensFromCommandLine(_ key: String, _ value: String, current: HarnessConfig) -> Bool {
        let on = ["true", "on", "yes", "1"].contains(value.lowercased())
        switch key {
        case "internet":
            return on && !current.internet
        case "autoApprove":
            return on && !current.autoApprove
        default:
            return false
        }
    }
}
