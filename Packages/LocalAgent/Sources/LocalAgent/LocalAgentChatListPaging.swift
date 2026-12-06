import Foundation
import Localization

public enum LocalAgentChatList: Equatable {
    case main
    case archive
    case folder(Int32)
}

public enum LocalAgentChatListPosition: Equatable {
    case offset(Int)
    case index(pinningIndex: UInt16?, peerId: Int64, namespace: Int32, id: Int32, timestamp: Int32)
}

public struct LocalAgentChatListEntry {
    public let chat: LocalAgentChat?
    public let position: LocalAgentChatListPosition

    public init(chat: LocalAgentChat?, position: LocalAgentChatListPosition) {
        self.chat = chat
        self.position = position
    }
}

public struct LocalAgentChatListSlice {
    public let entries: [LocalAgentChatListEntry]
    public let reachedEnd: Bool

    public init(entries: [LocalAgentChatListEntry], reachedEnd: Bool) {
        self.entries = entries
        self.reachedEnd = reachedEnd
    }
}

public extension LocalAgentChatListSlice {
    static func offset(in all: [LocalAgentChat]?, after position: LocalAgentChatListPosition?, count: Int) -> LocalAgentChatListSlice? {
        guard let all else {
            return nil
        }
        let start: Int
        switch position {
        case nil:
            start = 0
        case let .offset(value)?:
            start = max(0, value)
        case .index?:
            return nil
        }
        let taken = Array(all.dropFirst(start).prefix(count))
        let entries = taken.enumerated().map { LocalAgentChatListEntry(chat: $0.element, position: .offset(start + $0.offset + 1)) }
        return LocalAgentChatListSlice(entries: entries, reachedEnd: start + taken.count >= all.count)
    }
}

public extension LocalAgentEnvironment {
    func chatListSlice(_ list: LocalAgentChatList, after position: LocalAgentChatListPosition?, count: Int) -> LocalAgentChatListSlice? {
        switch list {
        case .main:
            return .offset(in: recentChats(limit: LocalAgentChatListCursors.scanLimit), after: position, count: count)
        case .archive:
            return .offset(in: archivedChats(limit: LocalAgentChatListCursors.scanLimit), after: position, count: count)
        case let .folder(id):
            return .offset(in: chats(inFolder: id, limit: LocalAgentChatListCursors.scanLimit), after: position, count: count)
        }
    }
}

final class LocalAgentChatListCursors {
    static let shared = LocalAgentChatListCursors()
    static let start = "start"
    static let lifetime: TimeInterval = 3600
    static let capacity = 64
    static let scanLimit = 1000
    static let budget: TimeInterval = 30

    private struct Stored {
        let list: LocalAgentChatList
        let position: LocalAgentChatListPosition
        let saved: Date
    }

    private let lock = NSLock()
    private var stored: [String: Stored] = [:]

    func save(_ position: LocalAgentChatListPosition, list: LocalAgentChatList, now: Date = Date()) -> String {
        let token = "c" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20)
        lock.lock()
        defer { lock.unlock() }
        stored = stored.filter { now.timeIntervalSince($0.value.saved) < LocalAgentChatListCursors.lifetime }
        while stored.count >= LocalAgentChatListCursors.capacity, let oldest = stored.min(by: { $0.value.saved < $1.value.saved })?.key {
            stored.removeValue(forKey: oldest)
        }
        stored[token] = Stored(list: list, position: position, saved: now)
        return token
    }

    enum Lookup: Equatable {
        case unknown
        case otherList
        case found(LocalAgentChatListPosition)
    }

    func lookup(_ token: String, list: LocalAgentChatList, now: Date = Date()) -> Lookup {
        lock.lock()
        defer { lock.unlock() }
        guard let found = stored[token], now.timeIntervalSince(found.saved) < LocalAgentChatListCursors.lifetime else {
            return .unknown
        }
        return found.list == list ? .found(found.position) : .otherList
    }
}

struct LocalAgentChatListPage {
    let chats: [LocalAgentChat]
    let next: LocalAgentChatListPosition?
    let done: Bool
    let stalled: Bool
}

extension LocalAgentActionDispatcher {
    func chatListPage(_ list: LocalAgentChatList, after start: LocalAgentChatListPosition?, limit: Int, permissions: LocalAgentPermissions, now: () -> Date = Date.init) -> LocalAgentChatListPage? {
        let deadline = now().addingTimeInterval(LocalAgentChatListCursors.budget)
        var found: [(chat: LocalAgentChat, position: LocalAgentChatListPosition)] = []
        var position = start
        var scanned = 0
        func stalled() -> LocalAgentChatListPage {
            return LocalAgentChatListPage(chats: found.map(\.chat), next: position, done: false, stalled: true)
        }
        while found.count <= limit {
            guard scanned < LocalAgentChatListCursors.scanLimit, now() < deadline else {
                return stalled()
            }
            guard let slice = environment.chatListSlice(list, after: position, count: min(100, limit + 1 - found.count + 20)) else {
                return scanned == 0 ? nil : stalled()
            }
            for entry in slice.entries where found.count <= limit {
                scanned += 1
                position = entry.position
                if let chat = entry.chat, !visible([chat], permissions: permissions).isEmpty {
                    found.append((chat, entry.position))
                }
            }
            if found.count > limit {
                break
            }
            if slice.reachedEnd {
                return LocalAgentChatListPage(chats: found.map(\.chat), next: nil, done: true, stalled: false)
            }
            if slice.entries.isEmpty {
                return stalled()
            }
        }
        return LocalAgentChatListPage(chats: found.prefix(limit).map(\.chat), next: found[limit - 1].position, done: false, stalled: false)
    }

    func pagedChatList(_ list: LocalAgentChatList, cursor: String, limit: Int, permissions: LocalAgentPermissions) -> Result<Any, LocalAgentActionError> {
        let start: LocalAgentChatListPosition?
        if cursor == LocalAgentChatListCursors.start {
            start = nil
        } else {
            switch LocalAgentChatListCursors.shared.lookup(cursor, list: list) {
            case .unknown:
                return .failure(.invalid("cursor is unknown or expired; start again with cursor \"start\""))
            case .otherList:
                return .failure(.invalid("this cursor belongs to another list; pass the same folder or archived as for the first page"))
            case let .found(position):
                start = position
            }
        }
        guard let page = chatListPage(list, after: start, limit: limit, permissions: permissions) else {
            if case .folder = list {
                return .failure(.failed(L.chats.actionsFolderChatsLoadFailed))
            }
            return .failure(.failed("the chat list didn't load; try again in a few seconds"))
        }
        var result: [String: Any] = ["chats": page.chats.map { $0.json }, "done": page.done]
        if !page.done, let next = page.next ?? start {
            result["next_cursor"] = LocalAgentChatListCursors.shared.save(next, list: list)
        } else if !page.done {
            result["next_cursor"] = LocalAgentChatListCursors.start
        }
        if page.stalled {
            result["note"] = "Telegram is still loading the rest of this list; call again with next_cursor in a few seconds."
        } else if page.done {
            result["note"] = "This is the last page. Chats that got a new message while you paged moved to the top of the list."
        }
        return .success(result)
    }
}
