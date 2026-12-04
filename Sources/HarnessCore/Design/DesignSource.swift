import Foundation

public struct DesignFailure: Error, Equatable {
    public enum Kind: Equatable {
        case resolve
        case locked
        case read
        case model
        case timeout
        case answer
        case apply
        case compile
        case telegram
        case refused
    }

    public let kind: Kind
    public let message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

public struct DesignSource {
    public struct Block: Equatable {
        public let open: Int
        public let close: Int
        public let depth: Int
        public let kind: Int
    }

    public let lines: [String]
    public let unit: Int?

    public init(_ text: String) {
        lines = text.components(separatedBy: "\n")
        unit = DesignSource.indentUnit(lines)
    }

    static func indentUnit(_ lines: [String]) -> Int? {
        var counts: [Int] = []
        for line in lines {
            if line.hasPrefix("\t") {
                return nil
            }
            let spaces = line.prefix { $0 == " " }.count
            if spaces > 0, spaces < line.count {
                counts.append(spaces)
            }
        }
        guard !counts.isEmpty else {
            return nil
        }
        for unit in [4, 2] where counts.filter({ $0 % unit == 0 }).count * 10 >= counts.count * 9 {
            return unit
        }
        return nil
    }

    static func indent(_ line: Substring) -> Int {
        return line.prefix { $0 == " " }.count
    }

    public func shown(_ index: Int) -> String {
        let line = lines[index]
        guard let unit else {
            return line
        }
        let spaces = line.prefix { $0 == " " }.count
        return String(repeating: "\t", count: spaces / unit) + String(repeating: " ", count: spaces % unit) + line.dropFirst(spaces)
    }

    public func restore(_ text: String) -> String {
        guard let unit, text.contains("\t") else {
            return text
        }
        return text.components(separatedBy: "\n").map { line in
            let tabs = line.prefix { $0 == "\t" }.count
            return tabs == 0 ? line : String(repeating: " ", count: tabs * unit) + line.dropFirst(tabs)
        }.joined(separator: "\n")
    }

    static let openers: [Character: Character] = ["{": "}", "[": "]", "(": ")"]

    public func blocks() -> [Block] {
        var found: [(open: Int, close: Int, indent: Int)] = []
        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let last = trimmed.last, let closer = DesignSource.openers[last] else {
                continue
            }
            let indent = DesignSource.indent(Substring(line))
            var cursor = index + 1
            var close: Int?
            while cursor < lines.count {
                let candidate = lines[cursor]
                let body = candidate.trimmingCharacters(in: .whitespaces)
                if !body.isEmpty {
                    let depth = DesignSource.indent(Substring(candidate))
                    if depth == indent, body.first == closer {
                        close = cursor
                        break
                    }
                    if depth < indent || (depth == indent && !body.hasPrefix("//")) {
                        break
                    }
                }
                cursor += 1
            }
            if let close, close - index > 3 {
                found.append((index, close, indent))
            }
        }
        return found.map { block in
            let depth = found.filter { $0.open < block.open && $0.close > block.close }.count
            var kind = 3
            if block.indent == 0 {
                let word = lines[block.open].split(separator: " ").first.map(String.init) ?? ""
                switch word {
                case "on": kind = 0
                case "state", "let", "var": kind = 1
                case "func": kind = 2
                default: kind = 3
                }
            }
            return Block(open: block.open, close: block.close, depth: depth, kind: kind)
        }
    }

    static func marker(_ range: ClosedRange<Int>) -> String {
        return "…|\(range.lowerBound + 1)-\(range.upperBound + 1) hidden"
    }

    public func render(budget: Int, keep: [ClosedRange<Int>] = []) -> (text: String, hidden: [ClosedRange<Int>]) {
        let sizes = lines.indices.map { "\($0 + 1)|".utf8.count + shown($0).utf8.count + 1 }
        var forced = [Bool](repeating: false, count: lines.count)
        for range in keep {
            let lower = max(0, range.lowerBound - 1)
            let upper = min(lines.count - 1, range.upperBound - 1)
            if lower <= upper {
                for index in lower ... upper {
                    forced[index] = true
                }
            }
        }
        var hidden = [Bool](repeating: false, count: lines.count)
        func size() -> Int {
            var total = 0
            var index = 0
            while index < lines.count {
                if hidden[index] {
                    var end = index
                    while end + 1 < lines.count, hidden[end + 1] {
                        end += 1
                    }
                    total += DesignSource.marker(index ... end).utf8.count + 1
                    index = end + 1
                } else {
                    total += sizes[index]
                    index += 1
                }
            }
            return total
        }
        var current = size()
        if current > budget {
            let candidates = blocks().filter { block in
                !(block.open + 1 ..< block.close).contains { forced[$0] }
            }.sorted { left, right in
                if left.kind != right.kind {
                    return left.kind < right.kind
                }
                let leftTop = left.depth == 0 ? 1 : 0
                let rightTop = right.depth == 0 ? 1 : 0
                if leftTop != rightTop {
                    return leftTop < rightTop
                }
                return (left.close - left.open) > (right.close - right.open)
            }
            for block in candidates where current > budget {
                let inner = block.open + 1 ..< block.close
                guard inner.contains(where: { !hidden[$0] }) else {
                    continue
                }
                for index in inner {
                    hidden[index] = true
                }
                current = size()
            }
        }
        if current > budget {
            var used = 0
            var full = false
            for index in lines.indices {
                if forced[index] {
                    hidden[index] = false
                    used += sizes[index]
                    continue
                }
                if hidden[index] {
                    continue
                }
                if full || used + sizes[index] + 48 > budget {
                    full = true
                    hidden[index] = true
                } else {
                    used += sizes[index]
                }
            }
        }
        var output: [String] = []
        var runs: [ClosedRange<Int>] = []
        var index = 0
        while index < lines.count {
            if hidden[index] {
                var end = index
                while end + 1 < lines.count, hidden[end + 1] {
                    end += 1
                }
                output.append(DesignSource.marker(index ... end))
                runs.append((index + 1) ... (end + 1))
                index = end + 1
            } else {
                output.append("\(index + 1)|" + shown(index))
                index += 1
            }
        }
        return (output.joined(separator: "\n"), runs)
    }

    public func numbered(_ range: ClosedRange<Int>) -> String {
        let lower = max(1, range.lowerBound)
        let upper = min(lines.count, range.upperBound)
        guard lower <= upper else {
            return ""
        }
        return (lower ... upper).map { "\($0)|" + shown($0 - 1) }.joined(separator: "\n")
    }
}
