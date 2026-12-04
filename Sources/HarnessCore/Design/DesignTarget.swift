import Foundation

struct DesignCandidate: Equatable {
    let id: String
    let title: String
    let kind: String
    let parent: String?
    let chrome: Bool
    let editable: Bool
    let locked: Bool
    let primary: Bool

    var isPart: Bool {
        kind == "module"
    }

    var tokens: [String] {
        let pieces = (id + " " + title).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        return pieces.filter { $0.count >= 3 }
    }
}

enum DesignTarget {
    static let readLimit = 8

    static let views = ["image(", "avatar(", "icon(", "button(", "media("]

    static let neighbours: [(stem: String, tokens: [String])] = [
        ("name", ["name"]), ("назван", ["name", "title"]), ("имен", ["name"]), ("имя", ["name"]), ("title", ["title", "name"]),
        ("заголов", ["title"]), ("подпис", ["caption", "subtitle"]), ("caption", ["caption"]), ("time", ["time"]), ("врем", ["time"]),
    ]

    static let places: [(stem: String, tokens: [String])] = [
        ("новост", ["news"]), ("лент", ["news", "feed"]), ("feed", ["news", "feed"]),
        ("настро", ["settings"]), ("чат", ["chat"]), ("переписк", ["chat"]), ("сообщен", ["chat", "message"]),
        ("профил", ["peerinfo", "profile"]), ("profile", ["peerinfo", "profile"]),
        ("звонк", ["calls", "call"]), ("контакт", ["contacts"]), ("истори", ["stories", "story"]),
        ("подар", ["gifts", "gift"]), ("звезд", ["stars"]), ("кошел", ["wallet"]), ("архив", ["archive"]),
        ("папк", ["folders"]), ("вкладк", ["tabbar"]), ("tab", ["tabbar"]), ("плеер", ["player", "playerbar"]),
        ("ассистент", ["ai"]), ("assistant", ["ai"]), ("поиск", ["search"]),
    ]

    static let elements: [(stem: String, needles: [String])] = [
        ("avatar", ["avatar"]), ("аватар", ["avatar"]), ("аву", ["avatar"]), ("авк", ["avatar"]),
        ("photo", ["avatar", "photo"]), ("фот", ["avatar", "photo"]), ("userpic", ["avatar"]),
        ("icon", ["image(", "icon"]), ("иконк", ["image(", "icon"]), ("значок", ["image(", "icon"]),
        ("badge", ["badge"]), ("бейдж", ["badge"]), ("button", ["button"]), ("кнопк", ["button"]),
        ("shimmer", ["shimmer", "skeleton"]), ("скелет", ["skeleton"]),
    ]

    static let ignored: Set<String> = ["the", "and", "for", "from", "with", "this", "that", "screen", "экран", "экране", "убери", "убрать", "remove", "hide", "make", "сделай"]

    static func words(_ text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted).filter { $0.count >= 3 && !ignored.contains($0) }
    }

    static func needles(_ request: String) -> [String] {
        var found: [String] = []
        for word in words(request) {
            for element in elements where word.hasPrefix(element.stem) {
                for needle in element.needles where !found.contains(needle) {
                    found.append(needle)
                }
            }
        }
        return found
    }

    static func isElementWord(_ word: String) -> Bool {
        elements.contains { word.hasPrefix($0.stem) }
    }

    static func placeTokens(_ request: String) -> [String] {
        var found: [String] = []
        for word in words(request) where !isElementWord(word) {
            let mapped = places.filter { word.hasPrefix($0.stem) }.flatMap { $0.tokens }
            for token in [word] + mapped where !found.contains(token) {
                found.append(token)
            }
        }
        return found
    }

    static func knownPlaces(_ request: String) -> [String] {
        let known = Set(places.flatMap { $0.tokens })
        var found: [String] = []
        for word in words(request) {
            let mapped = places.filter { word.hasPrefix($0.stem) }.flatMap { $0.tokens } + (known.contains(word) ? [word] : [])
            for token in mapped where !found.contains(token) {
                found.append(token)
            }
        }
        return found
    }

    static func listed(_ ids: [String], places: [String]) -> String? {
        let matching = ids.filter { id in
            guard let head = id.split(separator: ".").first.map(String.init) else {
                return false
            }
            return places.contains(head)
        }
        return matching.min { left, right in
            let leftHome = left.hasSuffix(".home") || !left.contains(".")
            let rightHome = right.hasSuffix(".home") || !right.contains(".")
            if leftHome != rightHome {
                return leftHome
            }
            return (left.count, left) < (right.count, right)
        }
    }

    static func names(_ candidate: DesignCandidate, place: [String]) -> Bool {
        let tokens = candidate.tokens
        return place.contains { word in
            tokens.contains { token in token == word || (word.count >= 4 && token.hasPrefix(word)) || (token.count >= 4 && word.hasPrefix(token)) }
        }
    }

    static func candidates(_ current: [String: Any]) -> [DesignCandidate] {
        let listed = current["screens"] as? [[String: Any]] ?? []
        return listed.compactMap { entry in
            guard let id = (entry["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                return nil
            }
            let kind = entry["kind"] as? String ?? "screen"
            let locked = entry["locked"] as? Bool ?? false
            return DesignCandidate(id: id, title: entry["title"] as? String ?? "", kind: kind, parent: entry["parent"] as? String, chrome: entry["chrome"] as? Bool ?? false,
                                   editable: entry["editable"] as? Bool ?? (kind != "module" && !locked), locked: locked, primary: entry["primary"] as? Bool ?? false)
        }
    }

    static func rank(_ kind: String) -> Int {
        switch kind {
        case "modal": return 0
        case "screen": return 1
        case "embedded": return 2
        default: return 3
        }
    }

    static func pool(request: String, candidates: [DesignCandidate]) -> (pool: [DesignCandidate], named: Bool) {
        let place = placeTokens(request)
        let named = candidates.filter { names($0, place: place) }
        let chosen = named.isEmpty ? candidates.filter { !$0.chrome } : named
        let ordered = chosen.enumerated().sorted { left, right in
            if left.element.primary != right.element.primary {
                return left.element.primary
            }
            let order = (rank(left.element.kind), left.offset)
            let other = (rank(right.element.kind), right.offset)
            return order < other
        }.map { $0.element }
        return (ordered, !named.isEmpty)
    }

    static func contains(_ source: String, needles: [String]) -> Bool {
        let text = source.lowercased()
        return needles.contains { text.contains($0) }
    }

    static func neighbourTokens(_ request: String) -> [String] {
        var found: [String] = []
        for word in words(request) {
            for entry in neighbours where word.hasPrefix(entry.stem) {
                for token in entry.tokens where !found.contains(token) {
                    found.append(token)
                }
            }
        }
        return found
    }

    static func score(_ source: String, needles: [String], neighbours: [String]) -> (best: Int, total: Int) {
        let lines = source.lowercased().components(separatedBy: "\n")
        var best = 0
        var total = 0
        for (index, line) in lines.enumerated() where needles.contains(where: { line.contains($0) }) && views.contains(where: { line.contains($0) }) {
            var value = 2
            let window = lines[max(0, index - 2) ... min(lines.count - 1, index + 2)]
            if !neighbours.isEmpty, window.contains(where: { near in near.contains("text(") && neighbours.contains { near.contains($0) } }) {
                value += 3
            }
            best = max(best, value)
            total += value
        }
        return (best, total)
    }

    static func describeParts(_ parts: [DesignCandidate]) -> String {
        let ids = parts.prefix(6).map { $0.id }.joined(separator: ", ")
        let parents = Array(Set(parts.compactMap { $0.parent })).sorted().joined(separator: ", ")
        return parents.isEmpty ? ids : "\(ids) (inside \(parents))"
    }
}
