import Foundation
import Localization
import LockdownMode

extension LocalAgentActionDispatcher {
    func newsJSON(_ posts: [LocalAgentPost], permissions: LocalAgentPermissions) -> [[String: Any]] {
        return posts.filter { !$0.chat.isNeverAvailable && !permissions.isBlocked($0.chat) }.map { post in
            var object = post.message.json
            object.removeValue(forKey: "outgoing")
            object.removeValue(forKey: "from")
            object["chat"] = post.chat.json
            if let link = LocalAgentActionDispatcher.link(post.chat, post.message.id) {
                object["link"] = link
            }
            return object
        }
    }

    static func link(_ chat: LocalAgentChat, _ messageId: Int32) -> String? {
        guard chat.kind == .channel || chat.kind == .group, let username = chat.username else {
            return nil
        }
        return "https://t.me/\(username)/\(messageId)"
    }

    func folder(_ params: [String: Any]) -> Result<LocalAgentFolder, LocalAgentActionError> {
        guard let reference = LocalAgentActionDispatcher.string(params["folder"]) ?? (params["folder"] as? NSNumber)?.stringValue else {
            return .failure(.invalid("folder is required"))
        }
        guard let folders = environment.folders() else {
            return .failure(.failed(L.localAgent.actionDispatcherParamsFoldersDidnTLoadTryAgain))
        }
        let match = Int32(reference).flatMap { id in folders.first { $0.id == id } }
            ?? folders.first { $0.title.caseInsensitiveCompare(reference) == .orderedSame }
            ?? folders.first { $0.title.localizedCaseInsensitiveContains(reference) }
        guard let match else {
            let names = folders.map { $0.title }.joined(separator: ", ")
            return .failure(.invalid("No folder matches \(reference). Folders: \(names.isEmpty ? "none" : names)."))
        }
        return .success(match)
    }

    func chats(_ params: [String: Any], key: String, permissions: LocalAgentPermissions) -> Result<[LocalAgentChat], LocalAgentActionError> {
        guard let raw = params[key] else {
            return .success([])
        }
        let references = (raw as? [Any]) ?? [raw]
        guard references.count <= 100 else {
            return .failure(.invalid("\(key) takes at most 100 chats"))
        }
        var result: [LocalAgentChat] = []
        for reference in references {
            switch chat(["chat": reference], permissions: permissions) {
            case let .success(chat):
                if !result.contains(where: { $0.id == chat.id }) {
                    result.append(chat)
                }
            case let .failure(error):
                return .failure(error)
            }
        }
        return .success(result)
    }

    func searchFilter(_ params: [String: Any], permissions: LocalAgentPermissions, messageFilters: Bool = false, now: Date = Date()) -> Result<LocalAgentSearchFilter, LocalAgentActionError> {
        var filter = LocalAgentSearchFilter()
        if let raw = LocalAgentActionDispatcher.string(params["type"]) {
            guard let type = LocalAgentMessageType(rawValue: raw.lowercased()) else {
                return .failure(.invalid("type must be one of \(LocalAgentMessageType.allCases.map { $0.rawValue }.joined(separator: ", "))"))
            }
            filter.type = type
        }
        if messageFilters, let value = params["types"] {
            guard let names = value as? [String], !names.isEmpty, names.allSatisfy({ LocalAgentContentType(rawValue: $0) != nil }) else {
                return .failure(.invalid("types must be a non-empty list of " + LocalAgentContentType.allCases.map(\.rawValue).joined(separator: ", ")))
            }
            filter.types = Set(names.compactMap(LocalAgentContentType.init(rawValue:)))
        }
        for (key, keyPath) in [("since", \LocalAgentSearchFilter.since), ("until", \LocalAgentSearchFilter.until)] where params[key] != nil {
            let date = messageFilters ? Self.filterDate(params[key], now: now) : Self.instant(params[key])
            guard let instant = date else {
                let formats = messageFilters ? "an ISO 8601 date, datetime, unix time or duration such as 24h or 7d" : "an ISO 8601 date or a unix time"
                return .failure(.invalid("\(key) must be \(formats)"))
            }
            let boundary = messageFilters ? Date(timeIntervalSince1970: instant.timeIntervalSince1970.rounded(.up)) : instant
            filter[keyPath: keyPath] = Self.unixTime(boundary)
        }
        if messageFilters, let since = filter.since, let until = filter.until, since >= until {
            return .failure(.invalid("since must be earlier than until"))
        }
        filter.tag = LocalAgentActionDispatcher.string(params["tag"])
        if messageFilters, params["forwarded"] != nil || params["forwarded_from"] != nil {
            let mode = params["forwarded"] == nil ? "only" : LocalAgentActionDispatcher.string(params["forwarded"])?.lowercased()
            guard let mode, ["only", "exclude"].contains(mode) else {
                return .failure(.invalid("forwarded must be only or exclude"))
            }
            var forwarded = LocalAgentForwardFilter(only: mode == "only")
            if params["forwarded_from"] != nil {
                switch chat(params, key: "forwarded_from", permissions: permissions) {
                case let .success(source):
                    forwarded.source = source
                case let .failure(error):
                    return .failure(error)
                }
            }
            filter.forwarded = forwarded
        }
        if messageFilters, let from = LocalAgentActionDispatcher.string(params["from"])?.lowercased(), ["me", "others"].contains(from) {
            filter.outgoing = from == "me"
            return .success(filter)
        }
        if params["from"] != nil {
            switch chat(params, key: "from", permissions: permissions) {
            case let .success(person):
                filter.from = person
            case let .failure(error):
                return .failure(error)
            }
        }
        return .success(filter)
    }

    func request(_ what: String) -> LocalAgentConfirmation {
        return LocalAgentConfirmation(title: L.localAgent.actionDispatcherParamsAgentRequest, text: L.localAgent.actionDispatcherParams(what), actionTitle: L.localAgent.actionDispatcherParamsAllow)
    }

    func messageId(_ params: [String: Any]) -> Result<Int32, LocalAgentActionError> {
        guard let id = LocalAgentActionDispatcher.optionalInt(params["message_id"]), id > 0, id <= Int(Int32.max) else {
            return .failure(.invalid("message_id is required"))
        }
        return .success(Int32(id))
    }

    func messageIds(_ params: [String: Any]) -> Result<[Int32], LocalAgentActionError> {
        let raw = (params["message_ids"] as? [Any]) ?? (params["message_id"].map { [$0] } ?? [])
        let ids = raw.compactMap { LocalAgentActionDispatcher.optionalInt($0) }.filter { $0 > 0 && $0 <= Int(Int32.max) }.map { Int32($0) }
        guard !ids.isEmpty, ids.count == raw.count, ids.count <= 100 else {
            return .failure(.invalid("message_ids must be 1 to 100 message ids"))
        }
        return .success(ids)
    }

    func visibleChats(limit: Int, permissions: LocalAgentPermissions) -> [LocalAgentChat] {
        return visible(environment.recentChats(limit: limit), permissions: permissions)
    }

    func visible(_ chats: [LocalAgentChat], permissions: LocalAgentPermissions) -> [LocalAgentChat] {
        return chats.filter { !$0.isNeverAvailable && !permissions.isBlocked($0) }
    }

    func confirmIfNeeded(_ rule: LocalAgentRule, _ confirmation: LocalAgentConfirmation) -> Result<Void, LocalAgentActionError> {
        guard isAuthorized else {
            return .failure(.passcodeLocked)
        }
        if let category = lockdownCategory, LockdownMode.effectiveRule(for: category, scope: .extended) == .never {
            return .failure(.lockdown(category.rawValue))
        }
        guard rule == .confirm || lockdownCategory.map({ LockdownMode.effectiveRule(for: $0, scope: .extended) == .ask }) == true else {
            return .success(())
        }
        let prepared = preparedForAlways(confirmation)
        if prepared.skip {
            return .success(())
        }
        var confirmation = prepared.confirmation
        confirmation.lockdownCategory = lockdownCategory
        confirmation.chatKey = confirmation.chatKey ?? chatKey
        confirmation.dispatched = true
        if approval == nil, confirmation.call == nil, !confirmation.handsOff, let current = currentCall {
            confirmation.call = LocalAgentDeferredCall(action: current.action, params: current.params, chatKey: chatKey, agent: callerAgent, fromHook: fromHook)
        }
        if let approval, !approval.take(confirmation) {
            return .failure(approval.isLate ? .approvalChanged : .declined)
        }
        LocalAgentUIControl.beginWaiting()
        let outcome: LocalAgentPendingConfirmation.Outcome = approval == nil ? environment.confirm(confirmation) : .approved
        LocalAgentUIControl.endWaiting()
        guard isAuthorized else {
            return .failure(.passcodeLocked)
        }
        switch outcome {
        case .approved:
            break
        case .declined:
            return .failure(.declined)
        case .expired:
            return .failure(.unanswered)
        case .deferred:
            return .failure(.awaitingApproval(LocalAgentAwaitingApproval(title: confirmation.title, expires: Date().addingTimeInterval(LocalAgentApprovalWindow.lifetime))))
        }
        if let category = lockdownCategory, LockdownMode.effectiveRule(for: category, scope: .extended) == .never {
            return .failure(.lockdown(category.rawValue))
        }
        return .success(())
    }

    func handOff(_ rule: LocalAgentRule, _ confirmation: LocalAgentConfirmation) -> Bool {
        guard isAuthorized, approval == nil, rule == .confirm, confirmation.draft?.peer != nil, confirmation.draft?.tool != nil, confirmation.draft?.params != nil else {
            return false
        }
        let prepared = preparedForAlways(confirmation)
        guard !prepared.skip else {
            return false
        }
        var confirmation = prepared.confirmation
        confirmation.handsOff = true
        confirmation.chatKey = confirmation.chatKey ?? chatKey
        return environment.handOff(confirmation)
    }

    static let draftKeys: [String: Set<String>] = [
        "send_message": ["text", "reply_to", "quote", "silent", "schedule_at", "when_online", "topic", "effect", "link_preview"],
        "send_file": ["name", "as", "caption", "topic"]
    ]
    static let maxDraftParams = 32_768

    static func draftParams(_ action: String, _ params: [String: Any], chat: LocalAgentChat, name: String? = nil) -> String? {
        guard let keys = draftKeys[action] else {
            return nil
        }
        var stored = params.filter { keys.contains($0.key) }
        stored["chat"] = chat.id
        if let name {
            stored["name"] = name
        }
        guard JSONSerialization.isValidJSONObject(stored), let data = try? JSONSerialization.data(withJSONObject: stored), data.count <= maxDraftParams else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func storedDraft(_ draft: AIAssistantRecord.Draft, file: Data?) -> (action: String, params: [String: Any])? {
        guard draft.state == .pending, draft.direct == true, let peer = draft.peer, let action = draft.tool, let keys = draftKeys[action], let json = draft.params, json.utf8.count <= maxDraftParams, let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any], object["chat"] as? String == String(peer) else {
            return nil
        }
        var params = object.filter { keys.contains($0.key) || $0.key == "chat" }
        if action == "send_file" {
            guard let file, !file.isEmpty else {
                return nil
            }
            params["data"] = file
        }
        return (action, params)
    }

    static let handedOffNote = L.localAgent.actionDispatcherParamsShownToTheUserInThisChatAsADraft

    func chat(_ params: [String: Any], key: String = "chat", permissions: LocalAgentPermissions) -> Result<LocalAgentChat, LocalAgentActionError> {
        let reference: String
        if let value = params[key] as? String {
            reference = value.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let value = params[key] as? NSNumber {
            reference = value.stringValue
        } else {
            return .failure(.invalid("\(key) is required"))
        }
        guard !reference.isEmpty, reference.count <= 256 else {
            return .failure(.invalid("\(key) is required"))
        }
        if reference.contains("/"), let link = LocalAgentActionDispatcher.parseLink(reference) {
            return linkChat(link, permissions: permissions)
        }
        guard reference.count <= 128 else { return .failure(.chatNotFound(reference)) }
        let matches = environment.chatCandidates(reference)
        if matches.count > 1 {
            let visible = matches.filter { !$0.isNeverAvailable && !permissions.isBlocked($0) && ($0.kind != .saved || permissions.savedMessages == .allow) }
            guard !visible.isEmpty else { return .failure(.chatNotFound(reference)) }
            guard permissions.rule(for: "search_chats") == .allow else {
                return .failure(.invalid("Ambiguous chat. Ask for the chat id or use search_chats."))
            }
            let candidates = visible.map(\.identity)
            let data = try? JSONSerialization.data(withJSONObject: candidates)
            return .failure(.invalid("ambiguous_chat: Ask which chat the user means and retry with its id. Candidates: " + (data.flatMap { String(data: $0, encoding: .utf8) } ?? "[]")))
        }
        guard let chat = matches.first else {
            return .failure(.chatNotFound(reference))
        }
        if chat.isNeverAvailable {
            return .failure(.neverAvailable(chat.title))
        }
        if permissions.isBlocked(chat) {
            return .failure(.blocked(chat.title))
        }
        return savedMessagesGate(chat, key: key, permissions: permissions).map { chat }
    }

    func text(_ params: [String: Any]) -> Result<String, LocalAgentActionError> {
        guard let text = params["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.invalid("text is required"))
        }
        guard text.count <= LocalAgentActionDispatcher.maxTextLength else {
            return .failure(.invalid("text is longer than \(LocalAgentActionDispatcher.maxTextLength) characters"))
        }
        return .success(text)
    }

    static func actionName(_ name: String) -> String {
        for prefix in ["mcp__telegram__", "telegram__", "telegram."] where name.hasPrefix(prefix) {
            return String(name.dropFirst(prefix.count))
        }
        return name
    }

    static func optionalInt(_ value: Any?) -> Int? {
        if let number = value as? NSNumber {
            return number.intValue
        }
        return (value as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    static let privacyKeys: [String: String] = ["phone_number": L.localAgent.actionDispatcherParamsSeeYourPhoneNumber, "last_seen": L.localAgent.actionDispatcherParamsSeeYourLastSeenTime, "profile_photo": L.localAgent.actionDispatcherParamsSeeYourProfilePhoto, "bio": L.localAgent.actionDispatcherParamsSeeYourBio, "birthday": L.localAgent.actionDispatcherParamsSeeYourBirthday, "forwards": L.localAgent.actionDispatcherParamsLinkToYourAccountWhenForwardingYourMessages, "calls": L.localAgent.actionDispatcherParamsCallYou, "voice_messages": L.localAgent.actionDispatcherParamsSendYouVoiceMessages, "group_invites": L.localAgent.actionDispatcherParamsAddYouToGroups]

    static let whenOnline: Int32 = 0x7ffffffe

    static func string(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    static func endOfDay(_ value: Any?, calendar: Calendar = .current) -> Int32? {
        if let text = string(value)?.trimmingCharacters(in: .whitespaces), text.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) != nil {
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])), let next = calendar.date(byAdding: .day, value: 1, to: day) else {
                return nil
            }
            return unixTime(next)
        }
        return instant(value).map { unixTime($0) }
    }

    static func filterDate(_ value: Any?, now: Date) -> Date? {
        guard let text = string(value) else { return instant(value) }
        guard text.utf8.count <= 64 else { return nil }
        if let unit = text.last, unit == "h" || unit == "d" {
            let digits = text.dropLast()
            guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let n = UInt32(digits) else { return nil }
            return now.addingTimeInterval(-Double(n) * (unit == "h" ? 3600 : 86400))
        }
        if let seconds = Int(text) { return Date(timeIntervalSince1970: TimeInterval(seconds)) }
        let pattern = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}(T([01][0-9]|2[0-3]):[0-5][0-9](:[0-5][0-9](\.[0-9]+)?)?(Z|[+-]([01][0-9]|2[0-3]):?[0-5][0-9])?)?$"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        let day = String(text.prefix(10))
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        guard let date = formatter.date(from: day), formatter.string(from: date) == day else { return nil }
        if text == day { return date }
        var time = String(text.dropFirst(11))
        let zone = time.firstIndex(where: { "Z+-".contains($0) }).map { index in
            let suffix = String(time[index...])
            time.removeSubrange(index...)
            return suffix
        } ?? "Z"
        if time.count == 5 { time += ":00" }
        formatter.formatOptions = time.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.date(from: day + "T" + time + zone)
    }

    static func instant(_ value: Any?) -> Date? {
        if let seconds = optionalInt(value) {
            return Date(timeIntervalSince1970: TimeInterval(seconds))
        }
        guard let text = string(value) else {
            return nil
        }
        let formatter = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds], [.withFullDate]] {
            formatter.formatOptions = options
            if let date = formatter.date(from: text) {
                return date
            }
        }
        return nil
    }

    static func date(_ value: Any?, now: Date = Date()) -> Int32? {
        guard let date = instant(value), date.timeIntervalSince(now) > 10, date.timeIntervalSince(now) < 365 * 24 * 3600 else {
            return nil
        }
        return unixTime(date)
    }

    static let timeWindow: ClosedRange<Int32> = 1 ... Int32.max - 40 * 86_400
    static let maxGiftIndex = 1000
    static let pointLimit: Double = 100_000

    static func pointProblem(_ x: Double?, _ y: Double?) -> String? {
        for value in [x, y].compactMap({ $0 }) where !value.isFinite || abs(value) > pointLimit {
            return "x and y are points within ±\(Int(pointLimit))"
        }
        return nil
    }

    static func unixTime(_ date: Date) -> Int32 {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite else {
            return seconds < 0 ? Int32.min : Int32.max
        }
        return Int32(clamping: Int(max(min(seconds.rounded(.down), 1e15), -1e15)))
    }

    static func int(_ value: Any?, default fallback: Int, range: ClosedRange<Int>) -> Int {
        let number = (value as? NSNumber)?.intValue ?? (value as? String).flatMap(Int.init) ?? fallback
        return min(max(number, range.lowerBound), range.upperBound)
    }
}

final class LocalAgentDraftApproval {
    private let lock = NSLock()
    private let peer: Int64?
    private let fingerprint: LocalAgentApprovalFingerprint?
    private var used = false

    init(peer: Int64) {
        self.peer = peer
        self.fingerprint = nil
    }

    init(approved fingerprint: LocalAgentApprovalFingerprint) {
        self.peer = nil
        self.fingerprint = fingerprint
    }

    var isLate: Bool {
        return fingerprint != nil
    }

    func take(_ confirmation: LocalAgentConfirmation) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !used else {
            return false
        }
        if let fingerprint {
            guard fingerprint.matches(confirmation) else {
                return false
            }
        } else if confirmation.draft?.peer == nil || confirmation.draft?.peer != peer {
            return false
        }
        used = true
        return true
    }
}
