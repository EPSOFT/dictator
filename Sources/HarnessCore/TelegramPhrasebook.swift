import Foundation

public final class TelegramPhrasebook {
    public enum Kind: String, Codable, CaseIterable {
        case unread
        case unreadCount = "unread_count"
        case chats
        case messages
        case lastMessage = "last_message"
        case unreadIn = "unread_in"
        case media

        var bare: Bool {
            self == .unread || self == .unreadCount || self == .chats
        }
    }

    public struct Phrase: Codable, Equatable {
        public var key: String
        public var kind: Kind
        public var count: Int?
        public var type: String?
        public var language: String?
        public var source: String
        public var added: Date
        public var uses: Int?
    }

    public struct Language: Codable, Equatable {
        public var words: [String] = []
        public var names: [String] = []
        public var generated: Date?
        public var failed: Date?
        public var seen: Int?
    }

    struct Stored: Codable {
        var phrases: [Phrase] = []
        var languages: [String: Language] = [:]
        var ambiguous: [String] = []
        var selected: String?
    }

    public static let chatSlot = "{chat}"
    public static let numberSlot = "{n}"
    static let maximumPhrases = 2000
    static let maximumWords = 8
    static let maximumPhraseLength = 80
    static let retryAfter: TimeInterval = 6 * 3600
    static let generationTokens = 2500
    static let generationTimeout = 90
    static let shortWords = 6
    static let sightings = 2
    static let shortCharacters = 60
    public static let source = "router"
    public static let generatedSource = "generated"

    private let lock = NSLock()
    private let url: URL?
    private let journal: Journal?
    private let now: () -> Date
    private var stored: Stored
    private var index: [String: Phrase] = [:]
    private var words: Set<String> = []
    private var joinedWords: [String] = []
    private var telegramNames: Set<String> = []
    private var generating: Set<String> = []

    public init(url: URL?, journal: Journal? = nil, now: @escaping () -> Date = Date.init) {
        self.url = url
        self.journal = journal
        self.now = now
        stored = StateFile.load(Stored.self, from: url, dates: true, journal: journal) ?? Stored()
        rebuild()
    }

    public var phrases: [Phrase] {
        lock.lock()
        defer { lock.unlock() }
        return stored.phrases
    }

    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return index.isEmpty
    }

    public var selected: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored.selected
        }
        set {
            let code = newValue.map(TextLanguage.base)
            lock.lock()
            let changed = stored.selected != code
            stored.selected = code
            lock.unlock()
            if changed {
                save()
            }
        }
    }

    public func language(_ code: String) -> Language? {
        lock.lock()
        defer { lock.unlock() }
        return stored.languages[TextLanguage.base(code)]
    }

    private func rebuild() {
        var built: [String: Phrase] = [:]
        for phrase in stored.phrases {
            built[phrase.key] = phrase
        }
        index = built
        let all = stored.languages.values.flatMap(\.words)
        words = Set(all.filter { !TelegramChatNames.isIdeographic($0) })
        joinedWords = all.filter { TelegramChatNames.isIdeographic($0) && $0.count >= 2 }
        telegramNames = Set(stored.languages.values.flatMap(\.names))
    }

    private func save() {
        guard let url else {
            return
        }
        lock.lock()
        let snapshot = stored
        lock.unlock()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }

    struct Shape {
        let key: String
        let numbers: [Int]
        let literals: Int
    }

    static func shape(_ words: [TelegramChatNames.Word], span: TelegramChatNames.Span?) -> Shape {
        var pieces: [String] = []
        var numbers: [Int] = []
        var literals = 0
        var position = 0
        while position < words.count {
            if let span, position == span.start {
                if let before = span.before, !before.isEmpty {
                    pieces.append(before)
                    literals += 1
                }
                pieces.append(chatSlot)
                if let after = span.after, !after.isEmpty {
                    pieces.append(after)
                    literals += 1
                }
                position += max(span.length, 1)
                continue
            }
            let word = words[position]
            if word.script == .digit, let value = number(word.exact) {
                pieces.append(numberSlot)
                numbers.append(value)
            } else {
                pieces.append(word.exact)
                literals += 1
            }
            position += 1
        }
        return Shape(key: pieces.joined(separator: " "), numbers: numbers, literals: literals)
    }

    static func number(_ digits: String) -> Int? {
        guard !digits.isEmpty, digits.count <= 6 else {
            return nil
        }
        var value = 0
        for character in digits {
            guard let digit = character.wholeNumberValue else {
                return nil
            }
            value = value * 10 + digit
        }
        return value
    }

    static func eligible(_ text: String) -> Bool {
        return TelegramRouter.considers(text) && text.allSatisfy { $0.isLetter || $0.isNumber || $0.isWhitespace || $0.isPunctuation }
    }

    public func intent(_ text: String, names: [TelegramChatNames.Name]) -> (intent: TelegramIntent, key: String)? {
        guard TelegramPhrasebook.eligible(text) else {
            return nil
        }
        let words = TelegramChatNames.tokens(text, lemmas: true)
        guard !words.isEmpty, words.count <= TelegramPhrasebook.maximumWords + 2 else {
            return nil
        }
        lock.lock()
        let known = index
        lock.unlock()
        guard !known.isEmpty else {
            return nil
        }
        let bare = TelegramPhrasebook.shape(words, span: nil)
        if bare.numbers.isEmpty, let phrase = known[bare.key], phrase.kind.bare {
            return TelegramPhrasebook.intent(phrase, chat: nil, numbers: []).map { ($0, phrase.key) }
        }
        for span in TelegramChatNames.spans(of: names, in: words) {
            let shape = TelegramPhrasebook.shape(words, span: span)
            if let phrase = known[shape.key], !phrase.kind.bare, let intent = TelegramPhrasebook.intent(phrase, chat: span.title, numbers: shape.numbers) {
                return (intent, phrase.key)
            }
        }
        return nil
    }

    static func intent(_ phrase: Phrase, chat: String?, numbers: [Int]) -> TelegramIntent? {
        let wanted = numbers.first ?? phrase.count ?? TelegramFastPath.defaultMessages
        switch phrase.kind {
        case .unread:
            return .unread
        case .unreadCount:
            return .unreadCount
        case .chats:
            return .listChats
        case .messages:
            guard let chat, numbers.count <= 1, (1 ... TelegramFastPath.maximumMessages).contains(wanted) else {
                return nil
            }
            return .lastMessages(chat: chat, count: wanted)
        case .lastMessage:
            guard let chat, numbers.isEmpty else {
                return nil
            }
            return .lastMessages(chat: chat, count: 1)
        case .unreadIn:
            guard let chat, numbers.isEmpty else {
                return nil
            }
            return .unreadIn(chat: chat)
        case .media:
            guard let chat, let type = phrase.type, TelegramRouter.shownMediaTypes.contains(type), numbers.count <= 1, (1 ... TelegramFastPath.maximumSearch).contains(wanted) else {
                return nil
            }
            return .media(chat: chat, type: type, count: wanted)
        }
    }

    public func used(_ key: String) {
        lock.lock()
        if let position = stored.phrases.firstIndex(where: { $0.key == key }) {
            stored.phrases[position].uses = (stored.phrases[position].uses ?? 0) + 1
            index[key] = stored.phrases[position]
        }
        lock.unlock()
        save()
    }

    @discardableResult
    public func learn(_ text: String, intent: TelegramIntent, names: [TelegramChatNames.Name] = []) -> Phrase? {
        guard TelegramPhrasebook.eligible(text) else {
            return nil
        }
        let words = TelegramChatNames.tokens(text, lemmas: true)
        guard !words.isEmpty, words.count <= TelegramPhrasebook.maximumWords + 2 else {
            return nil
        }
        var kind: Kind
        var chat: String?
        var count: Int?
        var type: String?
        switch intent {
        case .unread:
            kind = .unread
        case .unreadCount:
            kind = .unreadCount
        case .listChats:
            kind = .chats
        case let .lastMessages(title, wanted):
            kind = .messages
            chat = title
            count = wanted
        case let .unreadIn(title):
            kind = .unreadIn
            chat = title
        case let .media(title, mediaType, wanted):
            kind = .media
            chat = title
            count = wanted
            type = mediaType
        case .search, .day, .sentBy:
            return nil
        }
        var span: TelegramChatNames.Span?
        if let chat {
            let candidates = names.isEmpty ? [TelegramChatNames.Name(title: chat, person: true)] : names
            span = TelegramChatNames.spans(of: candidates, in: words).first { $0.title == chat }
            guard span != nil else {
                return nil
            }
        }
        let shape = TelegramPhrasebook.shape(words, span: span)
        guard shape.literals >= 1 else {
            return nil
        }
        switch kind {
        case .unread, .unreadCount, .chats, .unreadIn, .lastMessage:
            guard shape.numbers.isEmpty else {
                return nil
            }
            count = nil
        case .messages, .media:
            if shape.numbers.count == 1 {
                guard shape.numbers[0] == count else {
                    return nil
                }
                count = nil
            } else if !shape.numbers.isEmpty {
                return nil
            }
            if kind == .messages, count == 1 {
                kind = .lastMessage
                count = nil
            }
        }
        let phrase = Phrase(key: shape.key, kind: kind, count: count, type: type, language: TextLanguage.detect(text).map(TextLanguage.base), source: TelegramPhrasebook.source, added: now(), uses: nil)
        return insert(phrase) ? phrase : nil
    }

    @discardableResult
    func insert(_ phrase: Phrase) -> Bool {
        lock.lock()
        if stored.ambiguous.contains(phrase.key) {
            lock.unlock()
            return false
        }
        if let existing = stored.phrases.firstIndex(where: { $0.key == phrase.key }) {
            let old = stored.phrases[existing]
            if old.kind == phrase.kind, old.count == phrase.count, old.type == phrase.type {
                lock.unlock()
                return false
            }
            stored.phrases.remove(at: existing)
            stored.ambiguous.append(phrase.key)
            rebuild()
            lock.unlock()
            save()
            journal?.log("client", "phrasebook: a phrase was sorted two ways; it goes to the router from now on")
            return false
        }
        stored.phrases.append(phrase)
        if stored.phrases.count > TelegramPhrasebook.maximumPhrases {
            let generated = stored.phrases.filter { $0.source == TelegramPhrasebook.generatedSource }
            let learned = stored.phrases.filter { $0.source != TelegramPhrasebook.generatedSource }.sorted { ($0.uses ?? 0, $0.added) > ($1.uses ?? 0, $1.added) }
            stored.phrases = generated + learned.prefix(max(0, TelegramPhrasebook.maximumPhrases - generated.count))
        }
        rebuild()
        lock.unlock()
        save()
        return true
    }

    public func observe(_ text: String) -> String? {
        guard text.count >= 4, let detected = TextLanguage.detect(text) else {
            return nil
        }
        let code = TextLanguage.base(detected)
        lock.lock()
        stored.languages[code, default: Language()].seen = (stored.languages[code]?.seen ?? 0) + 1
        lock.unlock()
        return code
    }

    public func wanted() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var candidates: [String] = []
        if let selected = stored.selected {
            candidates.append(selected)
        }
        for (code, language) in stored.languages.sorted(by: { ($0.value.seen ?? 0) > ($1.value.seen ?? 0) }) where (language.seen ?? 0) >= TelegramPhrasebook.sightings && !candidates.contains(code) {
            candidates.append(code)
        }
        return candidates.filter { code in
            let language = stored.languages[code]
            let failedRecently = language?.failed.map { now().timeIntervalSince($0) < TelegramPhrasebook.retryAfter } ?? false
            return code != "en" && language?.generated == nil && !failedRecently && !generating.contains(code)
        }
    }

    public func mayBeAboutTelegram(_ text: String) -> Bool {
        let words = TelegramChatNames.tokens(text)
        lock.lock()
        let known = self.words
        let joined = joinedWords
        let telegram = telegramNames
        let languages = stored.languages
        lock.unlock()
        if words.contains(where: { known.contains($0.exact) || telegram.contains($0.exact) }) {
            return true
        }
        if words.contains(where: { word in word.script == .ideographic && joined.contains { word.exact.contains($0) } }) {
            return true
        }
        guard words.count <= TelegramPhrasebook.shortWords, text.count <= TelegramPhrasebook.shortCharacters, let detected = TextLanguage.detect(text) else {
            return false
        }
        let code = TextLanguage.base(detected)
        return code != "en" && languages[code]?.generated == nil
    }

    public func namesTelegram(_ text: String) -> Bool {
        let words = TelegramChatNames.tokens(text)
        lock.lock()
        let telegram = telegramNames
        lock.unlock()
        return words.contains { word in telegram.contains(word.exact) || (word.script == .ideographic && telegram.contains { $0.count >= 2 && word.exact.contains($0) }) }
    }

    public static func generationPrompt(language code: String) -> (system: String, user: String) {
        let system = "You write the phrase list a Telegram assistant uses to answer common requests without a model. Answer with one JSON object and nothing else."
        let user = """
        Language: \(TextLanguage.name(code)) (\(code)).

        List how people commonly type these requests to their Telegram assistant in this language, as whole messages written the way people type them (lowercase is fine, no final punctuation). Give 6 to 14 natural variants per list: casual and polite, with and without words like "please" or "me", with and without the words for "Telegram", "my" and "all", and every grammatical gender of the speaker where the words change. Use only this language.

        {
          "unread": [requests that ONLY ask what is unread, what is new or what they missed, across all their chats],
          "unread_count": [requests that ONLY ask how many unread messages or chats they have],
          "chats": [requests that ONLY ask to list their chats],
          "messages": [requests that ONLY ask to show the last {n} messages of the chat {chat}, and variants without {n} that ask for its latest messages; include the forms used for a person and for a group or channel],
          "last_message": [requests that ONLY ask to show the single last message of {chat}],
          "unread_in": [requests that ONLY ask to show the unread messages in {chat}],
          "words": [single words of this language, in all their common forms, meaning message, messages, chat, chats, unread, missed, conversation or inbox],
          "telegram": [how people write the name Telegram in this language, including casual names]
        }

        Write {chat} and {n} literally where the chat's name and the number go, and nothing else in braces. Never add a request that also asks for anything else (summarize, reply, translate, send, delete).
        """
        return (system, user)
    }

    public struct Generated: Equatable {
        public var phrases: [Phrase]
        public var words: [String]
        public var names: [String]
    }

    public static func parse(_ raw: String, language code: String, now: Date = Date()) -> Generated? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}"), start < end, let object = (try? JSONSerialization.jsonObject(with: Data(raw[start ... end].utf8))) as? [String: Any] else {
            return nil
        }
        let language = TextLanguage.base(code)
        let nonLatin = TextLanguage.script(language).map { $0 != "Latn" } ?? false
        func list(_ key: String) -> [String] {
            return (object[key] as? [Any] ?? []).compactMap { $0 as? String }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { text in
                !text.isEmpty && text.count <= maximumPhraseLength && !text.contains("\n") && !(nonLatin && text.replacingOccurrences(of: chatSlot, with: "").replacingOccurrences(of: numberSlot, with: "").filter(\.isLetter).allSatisfy(\.isASCII))
            }
        }
        var literal: [String] = []
        var phrases: [Phrase] = []
        var seen: [String: Kind] = [:]
        var conflicted = Set<String>()
        for kind in Kind.allCases where kind != .media {
            for text in list(kind.rawValue) {
                guard let shape = template(text), shape.literals >= 1 else {
                    continue
                }
                let chats = text.components(separatedBy: chatSlot).count - 1
                let numbers = text.components(separatedBy: numberSlot).count - 1
                switch kind {
                case .unread, .unreadCount, .chats:
                    guard chats == 0, numbers == 0 else { continue }
                case .messages:
                    guard chats == 1, numbers <= 1 else { continue }
                case .lastMessage, .unreadIn:
                    guard chats == 1, numbers == 0 else { continue }
                case .media:
                    continue
                }
                if let other = seen[shape.key], other != kind {
                    conflicted.insert(shape.key)
                    continue
                }
                seen[shape.key] = kind
                literal.append(text.replacingOccurrences(of: chatSlot, with: " ").replacingOccurrences(of: numberSlot, with: " "))
                phrases.append(Phrase(key: shape.key, kind: kind, count: nil, type: nil, language: language, source: generatedSource, added: now, uses: nil))
            }
        }
        phrases.removeAll { conflicted.contains($0.key) }
        var unique: [Phrase] = []
        var keys = Set<String>()
        for phrase in phrases where keys.insert(phrase.key).inserted {
            unique.append(phrase)
        }
        guard !unique.isEmpty, let detected = TextLanguage.detect(literal.joined(separator: ". "), minimumConfidence: 0.3), TextLanguage.base(detected) == language else {
            return nil
        }
        let words = list("words").filter { !$0.contains(" ") && $0.count <= 30 }.map(TextLanguage.exact).filter { $0.count >= 2 }
        let names = list("telegram").map(TextLanguage.exact).filter { $0.count >= 2 }
        return Generated(phrases: unique, words: Array(Set(words)).sorted(), names: Array(Set(names)).sorted())
    }

    static func template(_ text: String) -> Shape? {
        var pieces: [String] = []
        var literals = 0
        var rest = Substring(text)
        while !rest.isEmpty {
            let chat = rest.range(of: chatSlot)
            let number = rest.range(of: numberSlot)
            let next = [chat, number].compactMap { $0 }.min { $0.lowerBound < $1.lowerBound }
            let literal = next.map { rest[..<$0.lowerBound] } ?? rest
            let words = TelegramChatNames.tokens(String(literal))
            if words.contains(where: { $0.script == .digit }) {
                return nil
            }
            pieces += words.map(\.exact)
            literals += words.count
            guard let next else {
                break
            }
            pieces.append(next == chat ? chatSlot : numberSlot)
            rest = rest[next.upperBound...]
        }
        guard !pieces.isEmpty, pieces.count <= maximumWords + 2 else {
            return nil
        }
        return Shape(key: pieces.joined(separator: " "), numbers: [], literals: literals)
    }

    public func beginGenerating(_ code: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generating.insert(TextLanguage.base(code)).inserted
    }

    @discardableResult
    public func generate(_ code: String, complete: (_ system: String, _ user: String) -> Result<String, HarnessFailure>) -> Int {
        let language = TextLanguage.base(code)
        let prompt = TelegramPhrasebook.generationPrompt(language: language)
        let started = now()
        let result = complete(prompt.system, prompt.user)
        var added = 0
        var succeeded = false
        var outcome = "failed"
        switch result {
        case let .success(raw):
            if let generated = TelegramPhrasebook.parse(raw, language: language, now: now()) {
                for phrase in generated.phrases where insert(phrase) {
                    added += 1
                }
                lock.lock()
                stored.languages[language, default: Language()].words = generated.words
                stored.languages[language, default: Language()].names = generated.names
                stored.languages[language, default: Language()].generated = now()
                stored.languages[language, default: Language()].failed = nil
                rebuild()
                lock.unlock()
                succeeded = true
                outcome = "\(added) phrases, \(generated.words.count) words"
            } else {
                outcome = "an answer that didn't check out"
            }
        case let .failure(error):
            outcome = error.message
        }
        lock.lock()
        generating.remove(language)
        if !succeeded {
            stored.languages[language, default: Language()].failed = now()
        }
        lock.unlock()
        save()
        journal?.log("client", "phrasebook for \(language): \(outcome) in \(Int(now().timeIntervalSince(started) * 1000)) ms")
        return added
    }
}
