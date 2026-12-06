import Foundation

struct LocalAgentFilteredHistory {
    static let scanLimit = 500

    var messages: [LocalAgentMessage] = []
    var next: Int32?
    var scanned = 0
    var incomplete = false
    var earlierElsewhere = false
    var timedOut = false

    static func read(filter: LocalAgentSearchFilter, limit: Int, forward: Bool, anchor: Int32?, deadline: Date? = nil, fetch: (Int, Int32?) -> Result<LocalAgentHistoryPage, LocalAgentActionError>) -> Result<Self, LocalAgentActionError> {
        var result = Self()
        var cursor = anchor
        var seen = Set<Int32>()
        while result.scanned < scanLimit {
            if let deadline, deadline <= Date() {
                result.timedOut = true
                break
            }
            let size = min(100, scanLimit - result.scanned)
            let page: LocalAgentHistoryPage
            switch fetch(size, cursor) {
            case let .success(value): page = value
            case let .failure(error): return .failure(error)
            }
            result.incomplete = forward ? page.newerNotLoaded : page.olderNotLoaded
            result.earlierElsewhere = page.olderElsewhere
            let ordered = forward ? page.messages : Array(page.messages.reversed())
            var next = cursor
            for message in ordered.prefix(size) {
                result.scanned += 1
                guard seen.insert(message.id).inserted else { continue }
                if !message.details.sending {
                    if forward, let until = filter.until, message.date >= until { return .success(result) }
                    if !forward, let since = filter.since, message.date < since { return .success(result) }
                    next = message.id
                }
                if filter.matches(message) {
                    result.messages.append(message)
                    if result.messages.count == limit {
                        result.next = next
                        return .success(result)
                    }
                }
            }
            if result.incomplete {
                result.next = next
                break
            }
            guard ordered.count >= size, next != cursor else { break }
            cursor = next
            if result.scanned == scanLimit { result.next = cursor }
        }
        return .success(result)
    }
}

extension LocalAgentActionDispatcher {
    func messageSearchPage(_ query: String, scope: LocalAgentChat?, filter: LocalAgentSearchFilter, offset: Int, limit: Int, timeout: TimeInterval, visible: @escaping (LocalAgentChat) -> Bool) -> Result<LocalAgentSearchPage, LocalAgentActionError> {
        let scanHistory = filter.outgoing != nil || filter.forwarded != nil || !filter.types.isEmpty || (filter.from == nil && (filter.since != nil || filter.until != nil))
        guard let scope, query.isEmpty, filter.type == nil, filter.tag == nil, scanHistory else {
            return environment.foundMessages(query, in: scope, filter: filter, offset: offset, limit: limit, timeout: timeout, visible: visible)
        }
        return filteredHistory(in: scope, filter: filter, limit: offset + limit + 1, forward: false, anchor: nil, topic: nil, deadline: Date().addingTimeInterval(timeout)).map { read in
            let hits = read.messages.dropFirst(offset).prefix(limit).map { (scope, $0) }
            let stopped: LocalAgentSearchStop?
            if read.timedOut {
                stopped = .time
            } else if read.incomplete || read.earlierElsewhere {
                stopped = .failed
            } else {
                stopped = read.scanned == LocalAgentFilteredHistory.scanLimit ? .scanLimit : nil
            }
            return LocalAgentSearchPage(results: Array(hits), more: read.messages.count > offset + limit, stopped: stopped)
        }
    }

    func filteredHistory(in chat: LocalAgentChat, filter: LocalAgentSearchFilter, limit: Int, forward: Bool, anchor: Int32?, topic: Int64?, deadline: Date? = nil) -> Result<LocalAgentFilteredHistory, LocalAgentActionError> {
        var cursor = anchor
        if !forward, cursor == nil, let until = filter.until, until > Int32.min {
            switch environment.dayEdge(after: until - 1, in: chat, topic: topic) {
            case let .message(id): cursor = id
            case .elsewhere: return .failure(.failed(TelegramAgentEnvironment.earlierInOldGroup))
            case .unknown: break
            }
        }
        return LocalAgentFilteredHistory.read(filter: filter, limit: limit, forward: forward, anchor: cursor, deadline: deadline) { size, anchor in
            if forward {
                guard let page = self.environment.page(in: chat, limit: size, after: anchor, topic: topic) else {
                    return .failure(.failed(TelegramAgentEnvironment.newerNotLoaded))
                }
                return .success(page)
            }
            return self.environment.page(in: chat, limit: size, before: anchor, topic: topic)
        }
    }

    func readFilteredMessages(_ params: [String: Any], in chat: LocalAgentChat, permissions: LocalAgentPermissions, rule: LocalAgentRule, limit: Int, before: Int32?, after: Int32?, topic: Int64?, note: String) -> Result<Any, LocalAgentActionError> {
        let forward = after != nil || params["oldest"] as? Bool == true
        let prompt = forward ? L.messagesActions.readTheFirstMessagesIn(limit, chat.title) : L.messagesActions.readTheLastMessagesIn(limit, chat.title)
        return searchFilter(params, permissions: permissions, messageFilters: true).flatMap { parsed in
            var filter = parsed
            if let sender = filter.from, ![.user, .bot, .saved].contains(sender.kind) {
                return .failure(.invalid("from must be me, others or a user reference"))
            }
            if !forward, before == nil, params["date"] != nil {
                guard let end = Self.endOfDay(params["date"]) else { return .failure(.invalid("date must be an ISO 8601 date or datetime")) }
                filter.until = min(filter.until ?? Int32.max, end == Int32.max ? end : end + 1)
            }
            return self.confirmIfNeeded(rule, self.request(prompt)).flatMap {
                self.filteredHistory(in: chat, filter: filter, limit: limit, forward: forward, anchor: forward ? after : before, topic: topic).map { read in
                    let ordered = forward ? read.messages : Array(read.messages.reversed())
                    var result: [String: Any] = ["chat": chat.json, "messages": ordered.map(\.json), "note": note]
                    if forward && after == nil { result["first"] = true }
                    if let next = read.next { result[forward ? "next_after" : "next_before"] = Int(next) }
                    if read.incomplete {
                        result[forward ? "newer_not_loaded" : "older_not_loaded"] = forward ? TelegramAgentEnvironment.newerNotLoaded : TelegramAgentEnvironment.olderNotLoaded
                    }
                    if read.earlierElsewhere { result["earlier_history"] = TelegramAgentEnvironment.earlierInOldGroup }
                    if read.scanned == LocalAgentFilteredHistory.scanLimit, read.messages.count < limit, read.next != nil {
                        result["scan_limit_reached"] = true
                    }
                    if let asked = Self.optionalInt(params["limit"]), asked > limit { result["limited_to"] = limit }
                    return result
                }
            }
        }
    }
}
