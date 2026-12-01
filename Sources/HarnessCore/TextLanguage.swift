import Foundation
import NaturalLanguage

public enum TextLanguage {
    public static let minimumConfidence = 0.5
    static let functionClasses: Set<NLTag> = [.pronoun, .determiner, .particle, .preposition, .conjunction, .interjection, .classifier]
    static let nameClasses: Set<NLTag> = [.noun, .otherWord, .personalName, .placeName, .organizationName]

    public static func detect(_ text: String, minimumConfidence: Double = TextLanguage.minimumConfidence) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).max(by: { $0.value < $1.value }), best.value >= minimumConfidence, best.key != .undetermined else {
            return nil
        }
        return best.key.rawValue
    }

    public static func base(_ code: String) -> String {
        return code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { String($0).lowercased() } ?? code.lowercased()
    }

    public static func name(_ code: String) -> String {
        return Locale(identifier: "en_US_POSIX").localizedString(forLanguageCode: code) ?? code
    }

    public static func script(_ code: String) -> String? {
        return Locale.Language(identifier: code).maximalIdentifier.split(separator: "-").dropFirst().first.map(String.init)
    }

    private static let supportLock = NSLock()
    private static var supportCache: [String: Set<NLTagScheme>] = [:]

    public static func supports(_ scheme: NLTagScheme, language: String) -> Bool {
        supportLock.lock()
        defer { supportLock.unlock() }
        if let known = supportCache[language] {
            return known.contains(scheme)
        }
        let schemes = Set(NLTagger.availableTagSchemes(for: .word, language: NLLanguage(rawValue: language)))
        supportCache[language] = schemes
        return schemes.contains(scheme)
    }

    public struct Tagged: Equatable {
        public let range: Range<String.Index>
        public let lemma: String?
        public let lexicalClass: NLTag?

        public var isFunctionWord: Bool {
            lexicalClass.map { TextLanguage.functionClasses.contains($0) } ?? false
        }

        public var mayBeName: Bool {
            lexicalClass.map { TextLanguage.nameClasses.contains($0) } ?? true
        }
    }

    public static func tagged(_ text: String, language: String? = nil) -> [Tagged] {
        guard let language = language ?? detect(text) else {
            return []
        }
        let lemmas = supports(.lemma, language: language)
        let classes = supports(.lexicalClass, language: language)
        guard lemmas || classes else {
            return []
        }
        var schemes: [NLTagScheme] = []
        if lemmas {
            schemes.append(.lemma)
        }
        if classes {
            schemes.append(.lexicalClass)
        }
        let tagger = NLTagger(tagSchemes: schemes)
        tagger.string = text
        let whole = text.startIndex ..< text.endIndex
        tagger.setLanguage(NLLanguage(rawValue: language), range: whole)
        var result: [Tagged] = []
        tagger.enumerateTags(in: whole, unit: .word, scheme: schemes[0], options: [.omitWhitespace, .omitPunctuation, .omitOther]) { _, range in
            let lemma = lemmas ? tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue : nil
            let lexical = classes ? tagger.tag(at: range.lowerBound, unit: .word, scheme: .lexicalClass).0 : nil
            result.append(Tagged(range: range, lemma: lemma, lexicalClass: lexical))
            return true
        }
        return result
    }

    private static let functionLock = NSLock()
    private static var functionCache: [String: Set<String>] = [:]
    static let functionCacheLimit = 512

    public static func functionWords(in text: String) -> Set<String> {
        functionLock.lock()
        if let known = functionCache[text] {
            functionLock.unlock()
            return known
        }
        functionLock.unlock()
        var found = Set<String>()
        for word in tagged(text) where word.isFunctionWord {
            found.insert(text[word.range].lowercased())
        }
        functionLock.lock()
        if functionCache.count >= functionCacheLimit {
            functionCache.removeAll()
        }
        functionCache[text] = found
        functionLock.unlock()
        return found
    }

    public static func hasConjunction(_ text: String) -> Bool {
        return tagged(text).contains { $0.lexicalClass == .conjunction }
    }

    public static func latin(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        let transliterated = folded.applyingTransform(.toLatin, reverse: false) ?? folded
        let plain = transliterated.applyingTransform(.stripDiacritics, reverse: false) ?? transliterated
        return plain.lowercased()
    }

    public static func exact(_ text: String) -> String {
        let composed = text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        var scalars = String.UnicodeScalarView()
        for scalar in composed.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .format:
                continue
            default:
                scalars.append(scalar)
            }
        }
        return String(scalars).filter { $0.isLetter || $0.isNumber }
    }

    static let soundGroups: [Character: Character] = [
        "b": "p", "p": "p", "d": "t", "t": "t", "g": "k", "k": "k", "q": "k", "c": "k", "j": "s", "s": "s", "z": "s", "x": "s",
        "l": "l", "r": "l", "m": "m", "n": "m", "f": "f", "v": "f", "w": "f"
    ]

    public static func sound(_ word: String) -> String {
        var result = ""
        for character in latin(word) {
            guard let group = soundGroups[character], result.last != group else {
                continue
            }
            result.append(group)
        }
        return result
    }

    public static func distance(_ left: String, _ right: String) -> Int {
        let a = Array(left)
        let b = Array(right)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0 ... b.count)
        for i in 1 ... a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1 ... b.count {
                let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                current[j] = min(previous[j] + 1, current[j - 1] + 1, substitution)
            }
            previous = current
        }
        return previous[b.count]
    }
}
