import Foundation

enum AgentChatTitleMatch {
    private static let lookalikes: [Character: Character] = [
        "а": "a", "в": "b", "е": "e", "ё": "e", "з": "3", "и": "u", "й": "u", "к": "k", "м": "m", "н": "h", "о": "o",
        "п": "n", "р": "p", "с": "c", "т": "t", "у": "y", "х": "x", "ь": "b", "ч": "4", "ш": "w", "г": "r", "л": "n"
    ]

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func candidates(_ reference: String, among chats: [LocalAgentChat]) -> [LocalAgentChat] {
        let title = normalized(reference)
        guard !title.isEmpty else { return [] }
        var seen = Set<String>()
        let entries = chats.filter { !$0.isNeverAvailable && seen.insert($0.id).inserted }.map { chat in
            let name = normalized(chat.title)
            let compact = name.filter { $0.isLetter || $0.isNumber }
            return (chat: chat, title: name, compact: compact)
        }
        let exact = entries.filter { $0.title == title }
        if !exact.isEmpty { return exact.map(\.chat) }
        let compact = title.filter { $0.isLetter || $0.isNumber }
        guard !compact.isEmpty else { return [] }
        let compactMatches = entries.filter { $0.compact == compact }
        if !compactMatches.isEmpty { return compactMatches.map(\.chat) }
        if compact.count >= 3 {
            let prefix = entries.filter { $0.title.hasPrefix(title) }
            if !prefix.isEmpty { return prefix.map(\.chat) }
            let contains = entries.filter { $0.title.contains(title) }
            if !contains.isEmpty { return contains.map(\.chat) }
        }
        func skeleton(_ text: String) -> String {
            String(text.map { lookalikes[$0] ?? $0 })
        }
        let wanted = skeleton(compact)
        let folded = entries.map { (chat: $0.chat, key: skeleton($0.compact)) }
        let same = folded.filter { $0.key == wanted }
        if !same.isEmpty { return same.map(\.chat) }
        guard wanted.count >= 3 else { return [] }
        let prefix = folded.filter { $0.key.hasPrefix(wanted) }
        if !prefix.isEmpty { return prefix.map(\.chat) }
        return folded.filter { $0.key.contains(wanted) }.map(\.chat)
    }
}
