import Foundation

public enum DesignModel {
    public static let maxTokens = 2048
    public static let timeout = 20
    public static let refusedFor: TimeInterval = 6 * 3600

    static let fastest: [String: [String]] = [
        "anthropic": ["claude-haiku-5-5", "claude-haiku-5", "claude-haiku-4-5"],
        "chatgpt": ["gpt-6.1-mini", "gpt-6-mini", "gpt-5.5-mini", "gpt-5.1-codex-mini", "gpt-5-mini"],
        "openai": ["gpt-5.5-mini", "gpt-5.1-mini", "gpt-5-mini"],
        "xai": ["grok-4-fast-non-reasoning", "grok-4-fast"],
    ]

    static let openRouterFamilies: [(prefix: String, models: [String])] = [
        ("anthropic/", ["anthropic/claude-haiku-5.5", "anthropic/claude-haiku-5", "anthropic/claude-haiku-4.5"]),
        ("openai/", ["openai/gpt-5.5-mini", "openai/gpt-5.1-mini", "openai/gpt-5-mini"]),
        ("google/", ["google/gemini-3-flash", "google/gemini-2.5-flash"]),
        ("x-ai/", ["x-ai/grok-4-fast"]),
    ]

    public static func candidates(provider: String, model: String) -> [String] {
        if provider == "openrouter" {
            return openRouterFamilies.first { model.lowercased().hasPrefix($0.prefix) }?.models ?? []
        }
        return fastest[provider] ?? []
    }

    public static func pick(provider: String, model: String, fastModel: String, listed: Set<String>?, refused: Set<String> = []) -> String? {
        guard fastModel.isEmpty, let listed, !listed.isEmpty else {
            return nil
        }
        for candidate in candidates(provider: provider, model: model) {
            if listed.contains(candidate), !refused.contains(candidate) {
                return candidate
            }
            if let dated = listed.filter({ $0.hasPrefix(candidate + "-") && !refused.contains($0) }).sorted().last {
                return dated
            }
        }
        return nil
    }

    public static func lowestEffort(_ efforts: ModelEfforts?) -> String {
        guard let efforts, !efforts.levels.isEmpty else {
            return "low"
        }
        let order = ModelEffortCatalog.order
        return efforts.ids.min { (order.firstIndex(of: $0) ?? order.count) < (order.firstIndex(of: $1) ?? order.count) } ?? "low"
    }
}

public final class DesignModelChoice {
    public static let listLifetime: TimeInterval = 6 * 3600
    public static let listRetry: TimeInterval = 600

    private let lock = NSLock()
    private var refused: [String: Date] = [:]
    private var last: String?
    private var lists: [String: (ids: Set<String>, at: Date)] = [:]
    private var asked: [String: Date] = [:]
    private let now: () -> Date

    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    public func model(provider: String, model: String, fastModel: String, listed: Set<String>?) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let moment = now()
        refused = refused.filter { moment.timeIntervalSince($0.value) < DesignModel.refusedFor }
        let picked = DesignModel.pick(provider: provider, model: model, fastModel: fastModel, listed: listed, refused: Set(refused.keys))
        last = picked
        return picked
    }

    public func listed(provider: String) -> Set<String>? {
        lock.lock()
        defer { lock.unlock() }
        guard let list = lists[provider], now().timeIntervalSince(list.at) < DesignModelChoice.listLifetime else {
            return nil
        }
        return list.ids
    }

    public func shouldList(provider: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let moment = now()
        if let list = lists[provider], moment.timeIntervalSince(list.at) < DesignModelChoice.listLifetime {
            return false
        }
        if let last = asked[provider], moment.timeIntervalSince(last) < DesignModelChoice.listRetry {
            return false
        }
        asked[provider] = moment
        return true
    }

    public func store(_ ids: Set<String>, provider: String) {
        lock.lock()
        lists[provider] = (ids, now())
        lock.unlock()
    }

    public var current: String? {
        lock.lock()
        defer { lock.unlock() }
        return last
    }

    @discardableResult
    public func refuseCurrent() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let last else {
            return nil
        }
        refused[last] = now()
        self.last = nil
        return last
    }
}
