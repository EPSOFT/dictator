import Foundation

public struct DesignEdit: Equatable {
    public var old: String
    public var new: String
    public var line: Int?

    public init(old: String, new: String, line: Int? = nil) {
        self.old = old
        self.new = new
        self.line = line
    }

    var json: [String: Any] {
        var object: [String: Any] = ["old": old, "new": new]
        if let line {
            object["line"] = line
        }
        return object
    }
}

public struct DesignAnswer: Equatable {
    public var edits: [DesignEdit] = []
    public var summary = ""
    public var need: [ClosedRange<Int>] = []
    public var refusal: String?

    public static let maxEdits = 64
    public static let maxNeed = 4

    static func object(_ raw: String) -> [String: Any]? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```") {
            text = text.components(separatedBy: "\n").dropFirst().filter { !$0.hasPrefix("```") }.joined(separator: "\n")
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else {
            return nil
        }
        return (try? JSONSerialization.jsonObject(with: Data(text[start ... end].utf8))) as? [String: Any]
    }

    public static func parse(_ raw: String, lines: Int) -> Result<DesignAnswer, DesignFailure> {
        guard let object = object(raw) else {
            return .failure(DesignFailure(.answer, "the model's answer wasn't the JSON object the rules ask for"))
        }
        var answer = DesignAnswer()
        if let refusal = object["error"] as? String, !refusal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            answer.refusal = String(refusal.prefix(400))
            return .success(answer)
        }
        if let ranges = object["need"] as? [Any], !ranges.isEmpty {
            for item in ranges.prefix(maxNeed) {
                guard let pair = item as? [Any], pair.count == 2, let lower = (pair[0] as? NSNumber)?.intValue, let upper = (pair[1] as? NSNumber)?.intValue, lower <= upper else {
                    return .failure(DesignFailure(.answer, "need must be a list of [first line, last line] pairs"))
                }
                answer.need.append(max(1, lower) ... min(max(1, lines), upper))
            }
            return .success(answer)
        }
        guard let edits = object["edits"] as? [Any], !edits.isEmpty else {
            return .failure(DesignFailure(.answer, "the model's answer has no edits"))
        }
        guard edits.count <= maxEdits else {
            return .failure(DesignFailure(.answer, "the model's answer has more than \(maxEdits) edits"))
        }
        for (index, item) in edits.enumerated() {
            guard let edit = item as? [String: Any], let old = edit["old"] as? String, let new = edit["new"] as? String else {
                return .failure(DesignFailure(.answer, "edit \(index + 1) needs string old and new"))
            }
            answer.edits.append(DesignEdit(old: old, new: new, line: (edit["line"] as? NSNumber)?.intValue))
        }
        answer.summary = String(((object["summary"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        return .success(answer)
    }
}

public struct DesignPatch: Equatable {
    public var text: String
    public var wire: [[String: String]] = []
    public var touched: [ClosedRange<Int>] = []

    static let maxContext = 30

    static func occurrences(_ needle: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        while start < text.endIndex, let range = text.range(of: needle, options: .literal, range: start ..< text.endIndex) {
            found.append(range)
            start = text.index(after: range.lowerBound)
        }
        return found
    }

    static func line(of index: String.Index, in text: String) -> Int {
        return text[text.startIndex ..< index].reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    static func nearest(_ ranges: [Range<String.Index>], to hint: Int?, in text: String) -> Range<String.Index>? {
        guard ranges.count > 1 else {
            return ranges.first
        }
        guard let hint else {
            return nil
        }
        let scored = ranges.map { ($0, abs(line(of: $0.lowerBound, in: text) - hint)) }.sorted { $0.1 < $1.1 }
        guard scored[0].1 < scored[1].1 else {
            return nil
        }
        return scored[0].0
    }

    static func lineStart(_ index: String.Index, in text: String) -> String.Index {
        guard let newline = text[text.startIndex ..< index].lastIndex(of: "\n") else {
            return text.startIndex
        }
        return text.index(after: newline)
    }

    static func lineEnd(_ index: String.Index, in text: String) -> String.Index {
        return text[index...].firstIndex(of: "\n") ?? text.endIndex
    }

    static func loose(_ old: String, new: String, in text: String, hint: Int?) -> (range: Range<String.Index>, replacement: String)? {
        var oldLines = old.components(separatedBy: "\n")
        while let first = oldLines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            oldLines.removeFirst()
        }
        while let last = oldLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            oldLines.removeLast()
        }
        guard !oldLines.isEmpty else {
            return nil
        }
        let wanted = oldLines.map { $0.trimmingCharacters(in: .whitespaces) }
        let textLines = text.components(separatedBy: "\n")
        guard textLines.count >= wanted.count else {
            return nil
        }
        var starts: [Int] = []
        for start in 0 ... (textLines.count - wanted.count) where (0 ..< wanted.count).allSatisfy({ textLines[start + $0].trimmingCharacters(in: .whitespaces) == wanted[$0] }) {
            starts.append(start)
        }
        let start: Int
        if starts.count == 1 {
            start = starts[0]
        } else if starts.count > 1, let hint {
            let scored = starts.map { ($0, abs($0 + 1 - hint)) }.sorted { $0.1 < $1.1 }
            guard scored[0].1 < scored[1].1 else {
                return nil
            }
            start = scored[0].0
        } else {
            return nil
        }
        var offsets: [String.Index] = [text.startIndex]
        for (index, character) in zip(text.indices, text) where character == "\n" {
            offsets.append(text.index(after: index))
        }
        let lower = offsets[start]
        let upper = lineEnd(offsets[start + wanted.count - 1], in: text)
        let delta = DesignSource.indent(Substring(textLines[start])) - DesignSource.indent(Substring(oldLines[0]))
        let replacement = new.components(separatedBy: "\n").map { line -> String in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                return line
            }
            let spaces = DesignSource.indent(Substring(line))
            return String(repeating: " ", count: max(0, spaces + delta)) + line.dropFirst(spaces)
        }.joined(separator: "\n")
        return (lower ..< upper, replacement)
    }

    static func trimmedFragment(_ old: String, new: String, in text: String, hint: Int?) -> (range: Range<String.Index>, replacement: String)? {
        guard !old.contains("\n") else {
            return nil
        }
        let core = old.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty, core != old, let range = nearest(occurrences(core, in: text), to: hint, in: text) else {
            return nil
        }
        let leading = old.prefix { $0 == " " }.count
        let trailing = old.reversed().prefix { $0 == " " }.count
        var replacement = Substring(new)
        if replacement.prefix(leading).allSatisfy({ $0 == " " }) {
            replacement = replacement.dropFirst(min(leading, replacement.count))
        }
        if replacement.suffix(trailing).allSatisfy({ $0 == " " }) {
            replacement = replacement.dropLast(min(trailing, replacement.count))
        }
        return (range, String(replacement))
    }

    public static func apply(_ edits: [DesignEdit], to base: String, source: DesignSource, append: Bool = false) -> Result<DesignPatch, DesignFailure> {
        var patch = DesignPatch(text: base)
        for (index, edit) in edits.enumerated() {
            let number = index + 1
            let old = source.restore(edit.old)
            let new = source.restore(edit.new)
            if old.isEmpty {
                guard append, !new.isEmpty else {
                    return .failure(DesignFailure(.apply, "edit \(number) has no old text"))
                }
                let joiner = patch.text.isEmpty || patch.text.hasSuffix("\n") ? "" : "\n"
                let start = line(of: patch.text.endIndex, in: patch.text)
                patch.text += joiner + new
                patch.touched.append(start ... start + new.components(separatedBy: "\n").count)
                continue
            }
            let found = occurrences(old, in: patch.text)
            var target: (range: Range<String.Index>, replacement: String)?
            if let range = nearest(found, to: edit.line, in: patch.text) {
                target = (range, new)
            } else if found.count > 1 {
                return .failure(DesignFailure(.apply, "edit \(number): its old text occurs \(found.count) times; include a neighbouring line or pass its line"))
            } else {
                target = trimmedFragment(old, new: new, in: patch.text, hint: edit.line) ?? loose(old, new: new, in: patch.text, hint: edit.line)
            }
            guard let target else {
                return .failure(DesignFailure(.apply, "edit \(number): its old text isn't in the source; copy it exactly, with the indentation shown"))
            }
            var lower = lineStart(target.range.lowerBound, in: patch.text)
            var upper = lineEnd(target.range.upperBound, in: patch.text)
            var grown = 0
            while occurrences(String(patch.text[lower ..< upper]), in: patch.text).count > 1 {
                grown += 1
                guard grown <= maxContext, lower > patch.text.startIndex || upper < patch.text.endIndex else {
                    return .failure(DesignFailure(.apply, "edit \(number): the place it changes repeats in the source; include more of the lines around it"))
                }
                if lower > patch.text.startIndex, grown % 2 == 1 || upper == patch.text.endIndex {
                    lower = lineStart(patch.text.index(before: lower), in: patch.text)
                } else {
                    upper = lineEnd(patch.text.index(after: upper), in: patch.text)
                }
            }
            let oldWire = String(patch.text[lower ..< upper])
            let newWire = String(patch.text[lower ..< target.range.lowerBound]) + target.replacement + String(patch.text[target.range.upperBound ..< upper])
            let first = line(of: target.range.lowerBound, in: patch.text)
            let last = line(of: target.range.upperBound, in: patch.text)
            patch.touched.append(first ... max(first, last))
            patch.wire.append(["old": oldWire, "new": newWire])
            patch.text.replaceSubrange(lower ..< upper, with: newWire)
        }
        guard patch.text != base else {
            return .failure(DesignFailure(.apply, "the edits change nothing"))
        }
        return .success(patch)
    }
}
