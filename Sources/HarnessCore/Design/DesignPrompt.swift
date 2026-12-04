import Foundation

public struct DesignPrompt {
    public let system: String
    public let user: String
    public let hidden: [ClosedRange<Int>]
    public let sourceBytes: Int

    public static let limit = 24_000
    public static let requestLimit = 1_000
    public static let extraLimit = 3_000

    public var bytes: Int {
        return system.utf8.count + user.utf8.count
    }

    static let rules = """
    You change one screen of Telegram for macOS. Screens are written in Loom, a SwiftUI-like language: views such as VStack, HStack, Text and Image, modifiers such as .padding(h:v:), .font(size:weight:), .color(.name), .frame(width:height:) and .cornerRadius(n), and the prelude components and constants below.
    Reply with one JSON object and nothing else:
    {"edits":[{"old":"exact text from the source","new":"its replacement","line":first line number of old}],"summary":"what changed, in English, under 12 words"}
    - Copy old exactly from the source, without the "N|" prefix. Indentation is shown as tabs, one per level; write old and new the same way.
    - Change as little as possible; everything else stays byte for byte. Each old must be unique: a whole line, or two.
    - Prefer the prelude components and the layout constants over new views and literal numbers.
    - Keep every state slot, handler, id and import the screen has.
    - A line "…|A-B hidden" stands for source lines A to B. If you need them, reply {"need":[[A,B]]} instead of edits.
    - If the request can't be done on this screen, reply {"error":"why, in English"}.
    """

    static let componentRules = """
    - This source is the user's component library, shared by every screen. Change spacing and sizes across the app by overriding layout constants: one line "let pageInset = 16" each. To add a line, use an edit with old "" and the new line.
    """

    public static func make(screen: String, title: String, request: String, sheet: String, source: DesignSource, keep: [ClosedRange<Int>] = [], extra: String = "", components: Bool = false) -> DesignPrompt {
        let system = rules + (components ? "\n" + componentRules : "") + (sheet.isEmpty ? "" : "\n\n" + sheet)
        let name = title.isEmpty || title == screen ? screen : "\(screen) (\(title))"
        let wish = String(request.trimmingCharacters(in: .whitespacesAndNewlines).prefix(requestLimit))
        let header = "Screen: \(name)\nRequest: \(wish)\n\nSource:\n"
        let note = extra.isEmpty ? "" : "\n\n" + String(extra.prefix(extraLimit))
        let budget = max(1_000, limit - system.utf8.count - header.utf8.count - note.utf8.count - 64)
        let rendered = source.lines.count == 1 && source.lines[0].isEmpty ? (text: "(empty)", hidden: [ClosedRange<Int>]()) : source.render(budget: budget, keep: keep)
        return DesignPrompt(system: system, user: header + rendered.text + note, hidden: rendered.hidden, sourceBytes: rendered.text.utf8.count)
    }

    public static func retryNote(previous: DesignAnswer, problem: String, context: String) -> String {
        let edits = (try? JSONSerialization.data(withJSONObject: previous.edits.map(\.json), options: [.withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        var note = "Your previous edits: \(String(edits.prefix(1_200)))\nThey failed: \(problem)"
        if !context.isEmpty {
            note += "\nThe lines it points at, after your edits:\n\(context)"
        }
        note += "\nReply with the whole corrected set of edits against the source above."
        return note
    }
}

public enum DesignCheatSheet {
    public static let limit = 5_000

    static let builtInConstants = """
    - pageInset = 20: side inset of the page, cards and modal content
    - rowInset = 14: horizontal padding inside a row
    - headerInset = 34: where header and footer text starts
    - sectionGap = 20: the gap between sections
    - listRowHeight = 40: height of a standard row
    - cardCornerRadius = 20: corner radius of a card
    """

    static func cells(_ line: String) -> [String] {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|"), trimmed.hasSuffix("|") else {
            return []
        }
        return trimmed.dropFirst().dropLast().components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func shorten(_ text: String, _ length: Int) -> String {
        let plain = text.replacingOccurrences(of: "`", with: "")
        let clause = plain.components(separatedBy: ": ").first ?? plain
        return clause.count <= length ? clause : String(clause.prefix(length - 1)) + "…"
    }

    public static func make(prelude: String, components: String) -> String {
        var constants: [String] = []
        var views: [String] = []
        for line in prelude.components(separatedBy: "\n") {
            let row = cells(line)
            guard row.count >= 2, row[0].hasPrefix("`") else {
                continue
            }
            let name = row[0].replacingOccurrences(of: "`", with: "")
            if row.count >= 3, name.first?.isLowercase == true, name.allSatisfy({ $0.isLetter || $0.isNumber }) {
                constants.append("- \(name) = \(row[1].replacingOccurrences(of: "`", with: "")): \(shorten(row[2], 70))")
            } else if name.first?.isUppercase == true {
                views.append(String(name.prefix(90)))
            }
        }
        var out = "Layout constants (use the name, not the number; app-wide spacing changes go to them):\n"
        out += constants.isEmpty ? builtInConstants : constants.joined(separator: "\n")
        let own = components.components(separatedBy: "\n").compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("let ") {
                return String(trimmed.prefix(90))
            }
            if trimmed.hasPrefix("component ") {
                let head = trimmed.components(separatedBy: "{").first ?? trimmed
                return String(head.trimmingCharacters(in: .whitespaces).prefix(90))
            }
            return nil
        }
        var tail = ""
        if !own.isEmpty {
            tail = "\n\nThe user's components and overrides (components.loom):\n" + own.prefix(40).joined(separator: "\n")
        }
        if !views.isEmpty {
            var list = "\n\nPrelude components:\n"
            let room = limit - out.utf8.count - tail.utf8.count - list.utf8.count
            var used = 0
            var taken: [String] = []
            for view in views {
                let cost = view.utf8.count + 2
                guard used + cost <= room else {
                    break
                }
                used += cost
                taken.append(view)
            }
            list += taken.joined(separator: "; ")
            out += list
        }
        out += tail
        return out.utf8.count <= limit ? out : String(decoding: Data(out.utf8).prefix(limit), as: UTF8.self)
    }
}

public final class DesignCheatSheets {
    public static let versionLifetime: TimeInterval = 600

    private struct Stored: Codable {
        var key: String
        var text: String
    }

    private let url: URL?
    private let lock = NSLock()
    private var memory: Stored?
    private var version: (key: String, at: Date)?

    public init(url: URL?) {
        self.url = url
    }

    static func versionKey(_ object: [String: Any]) -> String {
        let parts = ["flavour", "build", "revision", "abi"].map { key -> String in
            if let value = object[key] as? String {
                return value
            }
            if let value = object[key] as? NSNumber {
                return value.stringValue
            }
            return "-"
        }
        return parts.joined(separator: "/")
    }

    public func forget() {
        lock.lock()
        memory = nil
        lock.unlock()
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func sheet(now: Date = Date(), action: (String, [String: Any]) -> ActionOutcome) -> (text: String, cached: Bool, key: String) {
        lock.lock()
        let known = version.flatMap { now.timeIntervalSince($0.at) < DesignCheatSheets.versionLifetime ? $0.key : nil }
        lock.unlock()
        let key: String
        if let known {
            key = known
        } else {
            if case let .success(data) = action("loom_version", [:]), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                key = DesignCheatSheets.versionKey(object)
            } else {
                key = "unversioned"
            }
            lock.lock()
            version = (key, now)
            lock.unlock()
        }
        lock.lock()
        if memory == nil, let url, let data = try? Data(contentsOf: url) {
            memory = try? JSONDecoder().decode(Stored.self, from: data)
        }
        if let memory, memory.key == key {
            lock.unlock()
            return (memory.text, true, key)
        }
        lock.unlock()
        var prelude = ""
        if case let .success(data) = action("loom_docs", ["topic": "prelude"]), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            prelude = object["text"] as? String ?? ""
        }
        var components = ""
        if case let .success(data) = action("loom_read_components", [:]), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            components = object["source"] as? String ?? ""
        }
        let text = DesignCheatSheet.make(prelude: prelude, components: components)
        guard !prelude.isEmpty else {
            return (text, false, key)
        }
        let stored = Stored(key: key, text: text)
        lock.lock()
        memory = stored
        lock.unlock()
        if let url, let data = try? JSONEncoder().encode(stored) {
            try? data.write(to: url, options: .atomic)
        }
        return (text, false, key)
    }
}
