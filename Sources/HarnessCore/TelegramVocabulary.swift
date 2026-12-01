import Foundation

public enum TelegramVocabulary {
    static let strongPrefixes: [String] = ["unread", "telegram"]
    static let weakPrefixes: [String] = ["messag", "msgs", "chat", "conversation"]
    static let weakWords: Set<String> = ["msg", "dm", "dms"]
    static let excluded: [String] = ["chatgpt", "chatbot"]
    static let telegramName = "telegram"
    static let telegramSound = TextLanguage.sound(telegramName)

    public static func namesTelegram(_ text: String) -> Bool {
        let words = text.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
        return words.contains(where: soundsLikeTelegram)
    }

    static func soundsLikeTelegram(_ word: String) -> Bool {
        let sound = TextLanguage.sound(word)
        guard sound.count >= 4, sound.first == telegramSound.first else {
            return false
        }
        if sound.hasPrefix(telegramSound) {
            return true
        }
        return sound.last == telegramSound.last && TextLanguage.distance(sound, telegramSound) <= 1
    }

    static let mailWords: [String] = ["mail", "email", "inbox"]
    static let unreadExceptions: [String] = ["unreadab"]
    static let instantWords = 6

    static let unreadWords: [String] = ["unread"]
    static let messageWords: Set<String> = ["messages", "msgs", "chats", "dms", "conversations"]
    static let showWords: [String] = ["show", "list", "show me"]
    static let countWords: [String] = ["how many"]
    static let glueWords: Set<String> = ["my", "all", "any", "the", "in"]

    static let exactUnread: [String] = ["do i have any unread messages", "do i have unread messages"]
    static let foldedExactUnread = Set(exactUnread.map(exactKey))

    static func exactKey(_ text: String) -> String {
        return TextLanguage.exact(text)
    }

    public static func instantUnread(_ text: String) -> TelegramIntent? {
        guard text.count <= shortCharacters, !text.hasPrefix("/") else {
            return nil
        }
        if text.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || $0.isPunctuation }), foldedExactUnread.contains(exactKey(text)) {
            return .unread
        }
        let folded = fold(text)
        guard !mailWords.contains(where: { folded.contains($0) }) else {
            return nil
        }
        var rest = " " + String(folded.map { $0.isLetter || $0.isNumber ? $0 : " " }).split(separator: " ").joined(separator: " ") + " "
        func strip(_ entries: [String]) -> Bool {
            var found = false
            for entry in entries.filter({ $0.contains(" ") }).sorted(by: { $0.count > $1.count }) {
                while let range = rest.range(of: " " + entry + " ") {
                    rest.replaceSubrange(range, with: "  ")
                    found = true
                }
            }
            return found
        }
        var counting = strip(countWords)
        _ = strip(showWords)
        let tokens = rest.split(separator: " ").map(String.init)
        guard tokens.count <= instantWords else {
            return nil
        }
        var unread = false
        let singleCount = Set(countWords.filter { !$0.contains(" ") })
        let singleShow = Set(showWords.filter { !$0.contains(" ") })
        for token in tokens {
            if unreadExceptions.contains(where: { token.hasPrefix($0) }) {
                return nil
            } else if unreadWords.contains(where: { token.hasPrefix($0) }) {
                unread = true
            } else if singleCount.contains(token) {
                counting = true
            } else if !(messageWords.contains(token) || singleShow.contains(token) || glueWords.contains(token) || soundsLikeTelegram(token)) {
                return nil
            }
        }
        guard unread else {
            return nil
        }
        return counting ? .unreadCount : .unread
    }

    static let shortWords = 5
    static let shortCharacters = 60

    static func fold(_ text: String) -> String {
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    public static func mentionsTelegram(_ text: String) -> Bool {
        let tokens = fold(text).split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init).filter { token in
            !excluded.contains(where: { token.hasPrefix($0) })
        }
        if tokens.contains(where: { token in strongPrefixes.contains(where: { token.hasPrefix($0) }) || soundsLikeTelegram(token) }) {
            return true
        }
        guard tokens.count <= shortWords, text.count <= shortCharacters else {
            return false
        }
        return tokens.contains(where: { token in weakWords.contains(token) || weakPrefixes.contains(where: { token.hasPrefix($0) }) })
    }
}
