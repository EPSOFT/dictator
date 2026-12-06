import Foundation

enum HistoryMarker {
    private static let expression: NSRegularExpression = {
        let url = CoreL10n.bundle.url(forResource: "history-marker", withExtension: "regex")!
        let pattern = try! String(contentsOf: url, encoding: .utf8)
        return try! NSRegularExpression(pattern: pattern.trimmingCharacters(in: .whitespacesAndNewlines))
    }()
    static let prefixes = ["[Completed ", "[Earlier assistant message.", "[Earlier attachment.", "[Earlier Telegram turns.", "<folded-history "]

    static func isMarker(_ candidate: String) -> Bool {
        let range = NSRange(candidate.startIndex..., in: candidate)
        return expression.firstMatch(in: candidate, options: .anchored, range: range)?.range == range
    }

    static func cleaned(_ text: String) -> String? {
        guard text.contains("expand_history") || text.contains("<folded-history") else { return text }
        var output = ""
        let filter = HistoryMarkerStream { output += $0 }
        filter.feed(text)
        let stripped = filter.finish()
        return stripped && output.isEmpty ? nil : output
    }
}

final class HistoryMarkerStream {
    private let forward: (String) -> Void
    private var pending = ""
    private var candidate = ""
    private var hasMarker = false

    init(forward: @escaping (String) -> Void) {
        self.forward = forward
    }

    func feed(_ delta: String) {
        var output = ""
        func emit(_ text: String) {
            output += pending
            output += text
            pending = ""
            hasMarker = false
        }
        for char in delta {
            if char == "[" || char == "<" {
                if !candidate.isEmpty { emit(candidate) }
                candidate = String(char)
            } else if !candidate.isEmpty {
                candidate.append(char)
                if char == "]" || char == ">" {
                    if HistoryMarker.isMarker(candidate) {
                        pending += candidate
                        hasMarker = true
                    } else {
                        emit(candidate)
                    }
                    candidate = ""
                } else if char.isNewline || candidate.utf8.count > 512 || !HistoryMarker.prefixes.contains(where: { candidate.hasPrefix($0) || $0.hasPrefix(candidate) }) {
                    emit(candidate)
                    candidate = ""
                }
            } else if char.isWhitespace {
                pending.append(char)
            } else {
                emit(String(char))
            }
        }
        if !output.isEmpty { forward(output) }
    }

    @discardableResult
    func finish() -> Bool {
        let stripped = hasMarker && candidate.isEmpty
        if !stripped && (!pending.isEmpty || !candidate.isEmpty) { forward(pending + candidate) }
        pending = ""
        candidate = ""
        hasMarker = false
        return stripped
    }
}
