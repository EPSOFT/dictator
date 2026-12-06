import Foundation

enum HistoryMarker {
    private static let prefixes = ["[Completed ", "[Earlier assistant message.", "[Earlier attachment.", "[Earlier Telegram turns."]
    private static let pattern = #"^\[(?:(?:Completed [A-Za-z0-9_., -]{1,240}|Earlier assistant message|Earlier attachment)\. Call mcp__harness__expand_history\(ref="[a-f0-9]{20}"\) alone to restore\.|Earlier Telegram turns\. Call mcp__harness__expand_history\(ref="[a-f0-9]{20}"\) alone for their full text if this request depends on them\.)\]$"#

    static func matches(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("[") else { return false }
        return trimmed.split(whereSeparator: \.isNewline).allSatisfy { matchesLine(String($0)) }
    }

    static func matchesLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || (trimmed.utf8.count <= 384 && trimmed.range(of: pattern, options: .regularExpression) != nil)
    }

    static func couldMatchLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.utf8.count <= 384 && prefixes.contains { $0.hasPrefix(trimmed) || trimmed.hasPrefix($0) }
    }
}

final class HistoryMarkerStream {
    private let forward: (String) -> Void
    private var held = ""
    private var line = ""
    private var passing = false

    init(forward: @escaping (String) -> Void) {
        self.forward = forward
    }

    func feed(_ delta: String) {
        if passing {
            forward(delta)
            return
        }
        held += delta
        let parts = delta.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        for part in parts.dropLast() {
            line += part
            guard HistoryMarker.matchesLine(line) else {
                flush()
                return
            }
            line = ""
        }
        if let last = parts.last { line += last }
        if !HistoryMarker.couldMatchLine(line) { flush() }
    }

    func flush() {
        if !held.isEmpty { forward(held) }
        held = ""
        line = ""
        passing = true
    }
}
