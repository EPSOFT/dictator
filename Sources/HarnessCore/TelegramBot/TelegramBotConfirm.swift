import Foundation

public struct TelegramBotAsk: Equatable {
    public var kind: String
    public var title: String
    public var text: String
    public var action: String
    public var lifetime: TimeInterval?
    public var always: String?
    public var once: String?

    public init(kind: String, title: String, text: String, action: String, always: String? = nil, once: String? = nil) {
        self.kind = kind
        self.title = title
        self.text = text
        self.action = action
        self.always = always.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64)) }.flatMap { $0.isEmpty ? nil : $0 }
        self.once = once.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}

public struct TelegramBotCallback: Equatable {
    public var id: String
    public var from: Int64
    public var chat: Int64?
    public var message: Int64?
    public var ephemeral: Int64?
    public var inlineMessage: String?
    public var data: String

    init?(_ update: [String: Any]) {
        guard let query = update["callback_query"] as? [String: Any], let id = query["id"] as? String, let from = ((query["from"] as? [String: Any])?["id"] as? NSNumber)?.int64Value else {
            return nil
        }
        let message = query["message"] as? [String: Any]
        self.id = id
        self.from = from
        chat = ((message?["chat"] as? [String: Any])?["id"] as? NSNumber)?.int64Value
        self.message = (message?["message_id"] as? NSNumber)?.int64Value
        ephemeral = (message?["ephemeral_message_id"] as? NSNumber)?.int64Value
        inlineMessage = (query["inline_message_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        data = query["data"] as? String ?? ""
    }
}

public enum TelegramBotConfirm {
    public static let timeout: TimeInterval = 170
    public static let longest: TimeInterval = 12 * 60 * 60
    public static let keep: TimeInterval = 600
    public static let earlyLimit = 256
    public static let website = "website"
    public static let remoteKinds: Set<String> = ["send_message", "edit_message", "send_file", "gmail-send", "macfile", website]
    public static let footer = CoreL10n.tr("telegramBotConfirm.answer.here.or.on.the.mac.the.first")
    public static let cancel = CoreL10n.tr("telegramBotConfirm.cancel")
    public static let expiredAnswer = CoreL10n.tr("telegramBotConfirm.this.request.isn.t.waiting.any.more")

    public enum Answer: Equatable {
        case approve
        case decline
        case always

        public var approved: Bool {
            return self != .decline
        }

        var data: String {
            switch self {
            case .approve: return "y"
            case .decline: return "n"
            case .always: return "a"
            }
        }
    }

    public enum Outcome: Equatable {
        case approvedHere
        case alwaysHere
        case declinedHere
        case approvedOnMac
        case declinedOnMac
        case expired

        var line: String {
            switch self {
            case .approvedHere: return CoreL10n.tr("telegramBotConfirm.approved.here")
            case .alwaysHere: return CoreL10n.tr("telegramBotConfirm.always.allowed.here")
            case .declinedHere: return CoreL10n.tr("telegramBotConfirm.declined.here")
            case .approvedOnMac: return CoreL10n.tr("telegramBotConfirm.approved.on.the.mac")
            case .declinedOnMac: return CoreL10n.tr("telegramBotConfirm.declined.on.the.mac")
            case .expired: return CoreL10n.tr("telegramBotConfirm.no.answer.in.time.nothing.was.done")
            }
        }

        var isOnMac: Bool {
            return self == .approvedOnMac || self == .declinedOnMac
        }

        func yields(to report: Outcome) -> Bool {
            return !isOnMac && self != report
        }
    }

    public static func allowsRemote(_ kind: String) -> Bool {
        return remoteKinds.contains(kind)
    }

    public static func token() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0 ... 255)
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public static func parse(_ data: String) -> (token: String, answer: Answer)? {
        let parts = data.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let answer = [Answer.approve, .decline, .always].first(where: { $0.data == parts[0] }), parts[1].count == 32, parts[1].allSatisfy(\.isHexDigit) else {
            return nil
        }
        return (String(parts[1]), answer)
    }

    static func body(_ ask: TelegramBotAsk, last: String) -> TelegramBotFormatted {
        var out = TelegramBotTextBuilder()
        out.append("🔐 ")
        let start = out.length
        out.append(String(ask.title.prefix(200)))
        out.mark("bold", from: start)
        let text = ask.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            out.append("\n")
            let quote = out.length
            out.append(String(text.prefix(3000)))
            out.mark(text.count > 600 ? "expandable_blockquote" : "blockquote", from: quote)
        }
        if let once = ask.once {
            out.append("\n")
            let note = out.length
            out.append(once)
            out.mark("italic", from: note)
        }
        out.append("\n\n" + last)
        return out.formatted
    }

    static func keyboard(_ ask: TelegramBotAsk, token: String) -> [String: Any] {
        let action = ask.action.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows: [[[String: Any]]] = [[
            ["text": "✅ " + String((action.isEmpty ? CoreL10n.tr("telegramBotConfirm.allow") : action).prefix(40)), "callback_data": Answer.approve.data + ":" + token, "style": "success"],
            ["text": ask.kind == website ? CoreL10n.tr("telegramBot.guest.button.deny") : cancel, "callback_data": Answer.decline.data + ":" + token, "style": "danger"],
        ]]
        if let always = ask.always {
            rows.append([["text": "🔓 " + always, "callback_data": Answer.always.data + ":" + token]])
        }
        return ["inline_keyboard": rows]
    }
}

public final class TelegramBotFirstAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var settled = false

    public init() {}

    public func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !settled else { return false }
        settled = true
        return true
    }

    public var isSettled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return settled
    }
}

public final class TelegramBotRemoteAsk {
    let token: String
    private weak var runner: TelegramBotRunner?

    init(token: String, runner: TelegramBotRunner) {
        self.token = token
        self.runner = runner
    }

    public func answeredOnMac(_ approved: Bool) {
        report(approved ? .approvedOnMac : .declinedOnMac)
    }

    public func expired() {
        report(.expired)
    }

    func report(_ outcome: TelegramBotConfirm.Outcome) {
        runner?.settleAsk(token, outcome: outcome)
    }
}

public final class TelegramBotConfirmDesk {
    final class Waiting {
        private let lock = NSLock()
        private var decision: String?
        let done = DispatchSemaphore(value: 0)
        var handle: TelegramBotRemoteAsk?
        var mac: TelegramBotConfirm.Outcome?
        var until: Date?
        var polling = true

        var answer: String {
            lock.lock()
            defer { lock.unlock() }
            return decision ?? "expired"
        }

        @discardableResult
        func decide(_ answer: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard decision == nil else { return false }
            decision = answer
            done.signal()
            return true
        }
    }

    private let ask: (TelegramBotAsk, @escaping (TelegramBotConfirm.Answer) -> Bool, @escaping () -> Void) -> TelegramBotRemoteAsk?
    private let now: () -> Date
    private let lock = NSLock()
    private var waiting: [String: Waiting] = [:]
    private var finished: [String: (handle: TelegramBotRemoteAsk?, at: Date, answer: String)] = [:]
    private var early: [String: (report: TelegramBotConfirm.Outcome, at: Date)] = [:]

    public init(now: @escaping () -> Date = Date.init, ask: @escaping (TelegramBotAsk, @escaping (TelegramBotConfirm.Answer) -> Bool, @escaping () -> Void) -> TelegramBotRemoteAsk?) {
        self.now = now
        self.ask = ask
    }

    static func validId(_ value: Any?) -> String? {
        guard let id = value as? String, (8 ... 64).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return nil
        }
        return id
    }

    @discardableResult
    private func pruneLocked() -> [TelegramBotRemoteAsk] {
        let moment = now()
        finished = finished.filter { moment.timeIntervalSince($0.value.at) < TelegramBotConfirm.timeout + TelegramBotConfirm.keep }
        early = early.filter { moment.timeIntervalSince($0.value.at) < TelegramBotConfirm.timeout }
        var lapsed: [TelegramBotRemoteAsk] = []
        for (id, entry) in waiting where !entry.polling {
            guard let until = entry.until, moment >= until else {
                continue
            }
            waiting.removeValue(forKey: id)
            guard entry.decide("expired") else {
                finished[id] = (entry.handle, moment, entry.answer)
                continue
            }
            finished[id] = (entry.handle, moment, "expired")
            if let handle = entry.handle {
                lapsed.append(handle)
            }
        }
        return lapsed
    }

    private func prune() {
        lock.lock()
        let lapsed = pruneLocked()
        lock.unlock()
        lapsed.forEach { $0.expired() }
    }

    public var waitingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiting.count
    }

    private func settle(_ id: String, _ entry: Waiting, answer: String) {
        lock.lock()
        if waiting[id] === entry {
            waiting.removeValue(forKey: id)
        }
        finished[id] = (entry.handle, now(), answer)
        lock.unlock()
    }

    private func collect(_ id: String, _ entry: Waiting, window: TimeInterval) -> (Int, [String: Any]) {
        if entry.done.wait(timeout: .now() + window) == .timedOut {
            lock.lock()
            if let until = entry.until, now() < until {
                entry.polling = false
                lock.unlock()
                return (200, ["answer": "waiting"])
            }
            lock.unlock()
            if entry.decide("expired") {
                entry.handle?.expired()
                settle(id, entry, answer: "expired")
                return (200, ["answer": "expired"])
            }
        }
        settle(id, entry, answer: entry.answer)
        return (200, ["answer": entry.answer])
    }

    public func confirm(_ object: [String: Any], timeout: TimeInterval = TelegramBotConfirm.timeout) -> (Int, [String: Any]) {
        guard let id = TelegramBotConfirmDesk.validId(object["id"]), let kind = object["kind"] as? String, let title = object["title"] as? String, !title.isEmpty else {
            return (400, ["error": "expected {\"id\", \"kind\", \"title\", \"text\"?, \"action\"?}"])
        }
        guard object["lockdown"] as? Bool != true else {
            return (200, ["answer": "none"])
        }
        let wait = min(max(timeout, 1), TelegramBotConfirm.timeout)
        let lifetime = min(max((object["lifetime"] as? NSNumber)?.doubleValue ?? 0, 0), TelegramBotConfirm.longest)
        let entry = Waiting()
        lock.lock()
        let lapsed = pruneLocked()
        if object["resume"] as? Bool == true {
            if let existing = waiting[id] {
                guard !existing.polling else {
                    lock.unlock()
                    lapsed.forEach { $0.expired() }
                    return (409, ["error": "this id is already waiting"])
                }
                existing.polling = true
                lock.unlock()
                lapsed.forEach { $0.expired() }
                return collect(id, existing, window: wait)
            }
            if let done = finished[id] {
                lock.unlock()
                lapsed.forEach { $0.expired() }
                return (200, ["answer": done.answer])
            }
        }
        if early.removeValue(forKey: id) != nil {
            finished[id] = (nil, now(), "mac")
            lock.unlock()
            lapsed.forEach { $0.expired() }
            return (200, ["answer": "mac"])
        }
        guard waiting[id] == nil, finished[id] == nil else {
            lock.unlock()
            lapsed.forEach { $0.expired() }
            return (409, ["error": "this id is already waiting"])
        }
        if lifetime > wait {
            entry.until = now().addingTimeInterval(lifetime)
        }
        waiting[id] = entry
        lock.unlock()
        lapsed.forEach { $0.expired() }
        var request = TelegramBotAsk(kind: kind, title: title, text: object["text"] as? String ?? "", action: object["action"] as? String ?? "", always: object["always"] as? String, once: object["once"] as? String)
        request.lifetime = entry.until == nil ? nil : lifetime
        lock.lock()
        let answered = entry.mac != nil
        lock.unlock()
        if answered {
            settle(id, entry, answer: "mac")
            return (200, ["answer": "mac"])
        }
        let handle = ask(request, { answer in
            switch answer {
            case .approve:
                return entry.decide("approved")
            case .decline:
                return entry.decide("declined")
            case .always:
                return entry.decide(request.always == nil ? "approved" : "always")
            }
        }, {
            entry.decide("none")
        })
        lock.lock()
        entry.handle = handle
        let mac = entry.mac
        lock.unlock()
        guard let handle else {
            let answer = mac == nil ? "none" : "mac"
            settle(id, entry, answer: answer)
            return (200, ["answer": answer])
        }
        if let mac {
            handle.report(mac)
        }
        return collect(id, entry, window: wait)
    }

    public func resolve(_ object: [String: Any]) -> (Int, [String: Any]) {
        guard let id = TelegramBotConfirmDesk.validId(object["id"]), let approved = object["approved"] as? Bool else {
            return (400, ["error": "expected {\"id\", \"approved\": true|false, \"outcome\"?}"])
        }
        let report: TelegramBotConfirm.Outcome = object["outcome"] as? String == "expired" ? .expired : (approved ? .approvedOnMac : .declinedOnMac)
        prune()
        lock.lock()
        if let entry = waiting[id] {
            entry.mac = entry.mac ?? report
            let handle = entry.handle
            let polling = entry.polling
            lock.unlock()
            handle?.report(report)
            if entry.decide("mac"), !polling {
                settle(id, entry, answer: "mac")
            }
            return (200, ["ok": true])
        }
        if let done = finished[id] {
            lock.unlock()
            guard let handle = done.handle else {
                return (200, ["ok": false])
            }
            handle.report(report)
            return (200, ["ok": true])
        }
        if early.count >= TelegramBotConfirm.earlyLimit, let oldest = early.min(by: { $0.value.at < $1.value.at })?.key {
            early.removeValue(forKey: oldest)
        }
        early[id] = (report, now())
        lock.unlock()
        return (200, ["ok": true])
    }
}
