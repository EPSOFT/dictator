import Foundation

public final class TelegramChatNames {
    public typealias Call = (_ action: String, _ params: [String: Any], _ account: String) -> ActionOutcome

    public struct Name: Equatable {
        public let title: String
        public let person: Bool

        public init(title: String, person: Bool) {
            self.title = title
            self.person = person
        }
    }

    public static let lifetime: TimeInterval = 1800
    public static let slowPause: TimeInterval = 24 * 3600
    public static let wait: TimeInterval = 0.6
    public static let slowCall: TimeInterval = 1.5
    static let maximumMentions = 5
    static let minimumSkeleton = 3

    private let call: Call
    private let connected: () -> Bool
    private let journal: Journal?
    private let now: () -> Date
    private let lock = NSLock()
    private var loaded: [String: (names: [Name], date: Date)] = [:]
    private var loading: Set<String> = []
    private var pausedUntil: [String: Date] = [:]

    public init(journal: Journal?, now: @escaping () -> Date = Date.init, connected: @escaping () -> Bool = { true }, call: @escaping Call) {
        self.call = call
        self.connected = connected
        self.journal = journal
        self.now = now
    }

    public func mentioned(in text: String, account: String) -> [String] {
        guard let names = names(account: account) else {
            return []
        }
        return TelegramChatNames.mentions(of: names, in: text)
    }

    func names(account: String) -> [Name]? {
        lock.lock()
        let current = loaded[account]
        let paused = pausedUntil[account].map { $0 > now() } ?? false
        let fresh = current.map { now().timeIntervalSince($0.date) < TelegramChatNames.lifetime } ?? false
        let starting = !paused && !fresh && !loading.contains(account) && connected()
        if starting {
            loading.insert(account)
        }
        lock.unlock()
        guard starting else {
            return current?.names
        }
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.load(account: account)
            done.signal()
        }
        if current == nil {
            _ = done.wait(timeout: .now() + TelegramChatNames.wait)
        }
        lock.lock()
        defer { lock.unlock() }
        return loaded[account]?.names ?? current?.names
    }

    private func load(account: String) {
        var names: [Name] = []
        var failed = false
        var declined = false
        var slowest: TimeInterval = 0
        requests: for (action, params, key) in [("list_chats", ["limit": 100] as [String: Any], ""), ("list_contacts", ["limit": 500] as [String: Any], "contacts")] {
            let started = now()
            let outcome = call(action, params, account)
            slowest = max(slowest, now().timeIntervalSince(started))
            switch outcome {
            case let .failure(message):
                failed = true
                if message.hasPrefix("The user declined") {
                    declined = true
                    break requests
                }
            case let .success(data):
                let object = try? JSONSerialization.jsonObject(with: data)
                let items = key.isEmpty ? object as? [[String: Any]] : (object as? [String: Any])?[key] as? [[String: Any]]
                names += (items ?? []).compactMap { item in
                    (item["title"] as? String).map { Name(title: $0, person: !key.isEmpty || item["type"] as? String == "user") }
                }
            }
        }
        var unique: [Name] = []
        var index: [String: Int] = [:]
        for name in names where TelegramChatNames.indexable(name.title) {
            if let existing = index[name.title] {
                unique[existing] = Name(title: name.title, person: unique[existing].person || name.person)
            } else {
                index[name.title] = unique.count
                unique.append(name)
            }
        }
        let slow = slowest > TelegramChatNames.slowCall
        lock.lock()
        loading.remove(account)
        if declined {
            pausedUntil[account] = .distantFuture
        } else if slow {
            pausedUntil[account] = now().addingTimeInterval(TelegramChatNames.slowPause)
        }
        if !failed || !unique.isEmpty {
            loaded[account] = (unique, now())
        }
        lock.unlock()
        if declined {
            journal?.log("client", "chat names for account \(account): Telegram declined a name lookup; not asking again until Dictator restarts")
        } else if slow {
            journal?.log("client", "chat names for account \(account): a list took \(String(format: "%.1f", slowest)) s (a confirmation or a slow Telegram); not loading them again for \(Int(TelegramChatNames.slowPause / 3600)) hours")
        }
    }

    public static func mentions(of titles: [String], in text: String) -> [String] {
        return mentions(of: titles.map { Name(title: $0, person: true) }, in: text)
    }

    public static func mentions(of names: [Name], in text: String) -> [String] {
        return spans(of: names, in: tokens(text, lemmas: true)).map(\.title)
    }

    public struct Span: Equatable {
        public let title: String
        public let start: Int
        public let length: Int
        public let before: String?
        public let after: String?
    }

    static func spans(of names: [Name], in words: [Word]) -> [Span] {
        guard !words.isEmpty else {
            return []
        }
        var full: [Span] = []
        var loose: [(title: String, words: [Word])] = []
        for name in names {
            guard let indexed = indexedTitle(name.title), !indexed.words.isEmpty else {
                continue
            }
            let title = indexed.words
            if let wanted = indexed.ideographicMatch {
                if let index = words.firstIndex(where: { $0.script == .ideographic && $0.exact.contains(wanted) }), let range = words[index].exact.range(of: wanted) {
                    let token = words[index].exact
                    full.append(Span(title: name.title, start: index, length: 1, before: String(token[..<range.lowerBound]), after: String(token[range.upperBound...])))
                }
                continue
            }
            if title.count <= words.count, let start = (0 ... (words.count - title.count)).first(where: { start in zip(title, words[start ..< start + title.count]).allSatisfy { sameWord($0, $1) } }) {
                full.append(Span(title: name.title, start: start, length: title.count, before: nil, after: nil))
                continue
            }
            if name.person, title.count >= 2 {
                loose.append((name.title, title))
            }
        }
        let taken = Set(full.flatMap { $0.start ..< $0.start + $0.length })
        var partial: [Int: [String]] = [:]
        for name in loose {
            if let position = words.indices.first(where: { index in !taken.contains(index) && name.words.contains { $0.capitalized && $0.folded.count >= 3 && sameWord($0, words[index]) } }) {
                partial[position, default: []].append(name.title)
            }
        }
        let unique = partial.filter { $0.value.count == 1 }.map { Span(title: $0.value[0], start: $0.key, length: 1, before: nil, after: nil) }
        let ordered = (full + unique).sorted { $0.start != $1.start ? $0.start < $1.start : $0.title.count > $1.title.count }
        return Array(ordered.prefix(maximumMentions))
    }

    enum Script {
        case latin
        case cyrillic
        case ideographic
        case digit
        case other
    }

    struct Word: Equatable {
        let folded: String
        let exact: String
        let parts: [String]
        let script: Script
        let capitalized: Bool
        let first: Bool
        let lemma: String?
    }

    static func script(_ character: Character) -> Script? {
        guard let scalar = character.unicodeScalars.first?.value else {
            return nil
        }
        if character == "'" || character == "’" {
            return nil
        }
        if character.unicodeScalars.first?.properties.numericType == .decimal {
            return .digit
        }
        switch scalar {
        case 0 ..< 0x250, 0x1E00 ... 0x1EFF:
            return .latin
        case 0x400 ... 0x52F:
            return .cyrillic
        case 0x3040 ... 0x30FF, 0x3400 ... 0x4DBF, 0x4E00 ... 0x9FFF, 0xAC00 ... 0xD7AF:
            return .ideographic
        default:
            return .other
        }
    }

    static func tokens(_ text: String, lemmas: Bool = false) -> [Word] {
        var pieces: [(text: String, script: Script, range: Range<String.Index>)] = []
        var current = ""
        var currentScript: Script?
        var start = text.startIndex
        var index = text.startIndex
        func flush() {
            if !current.isEmpty, let currentScript {
                pieces.append((current, currentScript, start ..< index))
            }
            current = ""
            currentScript = nil
        }
        while index < text.endIndex {
            let character = text[index]
            guard character.isLetter || character.isNumber || character == "'" || character == "’" else {
                flush()
                index = text.index(after: index)
                continue
            }
            let kind = script(character)
            if let kind, let existing = currentScript, kind != existing {
                flush()
            }
            if current.isEmpty {
                start = index
            }
            if let kind {
                currentScript = kind
            }
            current.append(character)
            index = text.index(after: index)
        }
        flush()
        var lemmaAt: [Range<String.Index>: String] = [:]
        if lemmas {
            for tagged in TextLanguage.tagged(text) where tagged.mayBeName {
                if let lemma = tagged.lemma {
                    lemmaAt[tagged.range] = lemma
                }
            }
        }
        var words: [Word] = []
        for piece in pieces {
            let parts = piece.text.split(whereSeparator: { $0 == "'" || $0 == "’" }).map { fold(String($0)) }.filter { !$0.isEmpty }
            let word = Word(folded: fold(piece.text), exact: TextLanguage.exact(piece.text), parts: parts.count > 1 ? parts : [], script: piece.script, capitalized: piece.text.first?.isUppercase == true, first: words.isEmpty, lemma: lemmaAt[piece.range].map(fold))
            if !word.folded.isEmpty {
                words.append(word)
            }
        }
        return words
    }

    private struct IndexedTitle {
        let words: [Word]
        let ideographicMatch: String?
    }

    private static let titleLock = NSLock()
    private static var titleCache: [String: IndexedTitle] = [:]
    static let titleCacheLimit = 4096

    private static func indexedTitle(_ title: String) -> IndexedTitle? {
        if let known = titleLock.withLock({ titleCache[title] }) {
            return known
        }
        let ideographic = isIdeographic(title)
        guard indexable(title, ideographic: ideographic) else {
            return nil
        }
        let indexed = IndexedTitle(words: tokens(title), ideographicMatch: ideographic ? TextLanguage.exact(title) : nil)
        titleLock.withLock {
            if titleCache.count >= titleCacheLimit {
                titleCache.removeAll()
            }
            titleCache[title] = indexed
        }
        return indexed
    }

    static func fold(_ text: String) -> String {
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static let maximumEnding = 4
    static let shortStem = 4
    static let changedStem = 5

    static func sameWord(_ titleWord: Word, _ textWord: Word) -> Bool {
        guard titleWord.script == textWord.script else {
            return false
        }
        let title = titleWord.folded
        if title == textWord.folded || textWord.parts.contains(title) || textWord.lemma == title {
            return true
        }
        guard textWord.capitalized, titleWord.script != .digit, titleWord.script != .ideographic else {
            return false
        }
        let word = textWord.folded
        let common = zip(title, word).prefix(while: { $0 == $1 }).count
        let ending = word.count - common
        guard ending >= 1, ending <= (textWord.first ? 1 : maximumEnding) else {
            return false
        }
        if common == title.count {
            return title.count >= shortStem || (title.count == minimumSkeleton && ending == 1 && !textWord.first)
        }
        return common == title.count - 1 && title.count >= changedStem && ending <= maximumEnding - 1 && !textWord.first
    }

    static func indexable(_ name: String, ideographic: Bool? = nil) -> Bool {
        return fold(name).count >= ((ideographic ?? isIdeographic(name)) ? 2 : minimumSkeleton)
    }

    static func isIdeographic(_ name: String) -> Bool {
        let letters = name.filter { $0.isLetter }
        return !letters.isEmpty && letters.allSatisfy { script($0) == .ideographic }
    }
}
