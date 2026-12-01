import Foundation

public final class RememberedAnswers: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let key: String
        public let script: String
        public let title: String
        public let allowed: Bool
        public let at: Date
    }

    public var onChange: (() -> Void)?

    private let url: URL
    private let journal: Journal?
    private let lock = NSLock()
    private var entries: [String: Entry]

    public init(url: URL, journal: Journal?) {
        self.url = url
        self.journal = journal
        let stored = (try? Data(contentsOf: url)).flatMap { try? RememberedAnswers.decoder.decode([Entry].self, from: $0) } ?? []
        entries = Dictionary(stored.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
    }

    public var all: [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries.values.sorted { $0.at > $1.at }
    }

    public func answer(for confirmation: MacConfirmation) -> Bool? {
        guard let key = confirmation.memoryKey else {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        return entries[key]?.allowed
    }

    public func remember(_ confirmation: MacConfirmation, allowed: Bool) {
        guard let key = confirmation.memoryKey else {
            return
        }
        let entry = Entry(key: key, script: confirmation.script, title: confirmation.title, allowed: allowed, at: Date())
        do {
            try update { $0[key] = entry }
        } catch {
            journal?.log("confirm", "couldn't save the remembered answer")
            return
        }
        journal?.log("confirm", "\(confirmation.script): the user chose to \(allowed ? "always allow" : "never allow") “\(confirmation.title)”")
        onChange?()
    }

    public func forget(_ key: String) throws {
        guard let removed = try update({ $0.removeValue(forKey: key) }) else {
            return
        }
        journal?.log("confirm", "\(removed.script): forgot the remembered answer to “\(removed.title)”; Dictator asks again")
        onChange?()
    }

    @discardableResult
    private func update<T>(_ change: (inout [String: Entry]) -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        var updated = entries
        let result = change(&updated)
        if updated != entries {
            let data = try RememberedAnswers.encoder.encode(updated.values.sorted { $0.key < $1.key })
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            entries = updated
        }
        return result
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
