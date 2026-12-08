import Foundation

enum LLMRequestJSON {
    static func project(_ request: inout [String: Any]) {
        let batches = request.removeValue(forKey: "dictator_fold_batches") as? [[Any]] ?? []
        guard var messages = request["messages"] as? [[String: Any]] else { return }
        let latest = messages.lastIndex { $0["role"] as? String == "assistant" } ?? 0
        for batch in batches.reversed() {
            guard batch.count == 3, let start = batch[0] as? Int, let count = batch[1] as? Int,
                  let stub = batch[2] as? String, stub.utf8.count <= 512, start >= 0, start < latest,
                  count > 1, count <= latest - start, start + count <= messages.count,
                  let calls = messages[start]["tool_calls"] as? [[String: Any]], calls.count == count - 1,
                  messages[start]["role"] as? String == "assistant" else { continue }
            let span = start..<(start + count)
            let outputs = messages[span].dropFirst()
            let ids = Set(calls.compactMap { $0["id"] as? String })
            guard ids.count == calls.count, outputs.allSatisfy({ $0["role"] as? String == "tool" }),
                  Set(outputs.compactMap { $0["tool_call_id"] as? String }) == ids else { continue }
            guard var call = calls.first, let id = call["id"] as? String, var function = call["function"] as? [String: Any] else { continue }
            function["arguments"] = "{}"
            call["function"] = function
            var folded: [String: Any] = ["role": "assistant", "tool_calls": [call]]
            for key in ["reasoning_content", "reasoning"] {
                if let thought = messages[start][key] as? String { folded[key] = thought.isEmpty ? thought : " " }
            }
            messages.replaceSubrange(span, with: [
                folded,
                ["role": "tool", "tool_call_id": id, "content": stub]
            ])
        }
        let tools = request["tools"] as? [[String: Any]] ?? []
        let hasHistoryTool = tools.contains { tool in
            let name = (tool["function"] as? [String: Any])?["name"] as? String
            return name == "tool_search" || name == "mcp__harness__expand_history"
        }
        if !hasHistoryTool {
            let latest = messages.lastIndex { $0["role"] as? String == "assistant" } ?? 0
            var originals: [Data: String] = [:]
            for index in 0..<latest where messages[index]["role"] as? String == "tool" {
                guard let output = messages[index]["content"] as? String, output.utf8.count > 2048,
                      let id = messages[index]["tool_call_id"] as? String, !id.isEmpty, id.utf8.count <= 128,
                      id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { continue }
                let bytes = Data(output.utf8)
                if let original = originals[bytes] {
                    messages[index]["content"] = "[Identical full tool output above at call_id \(original).]"
                } else {
                    originals[bytes] = id
                }
            }
        }
        request["messages"] = messages
    }

    static func encode(_ request: [String: Any], historyKey: String) throws -> Data {
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        var settings = request
        var data = Data([0x7b])
        func append(_ key: String, _ value: Any?) throws {
            guard let value else { return }
            if data.count > 1 { data.append(0x2c) }
            data.append(contentsOf: "\"\(key)\":".utf8)
            data.append(try JSONSerialization.data(withJSONObject: value, options: options))
        }
        let history = settings.removeValue(forKey: historyKey)
        try append("tools", settings.removeValue(forKey: "tools"))
        try append("instructions", settings.removeValue(forKey: "instructions"))
        if !settings.isEmpty {
            if data.count > 1 { data.append(0x2c) }
            data.append(try JSONSerialization.data(withJSONObject: settings, options: options).dropFirst().dropLast())
        }
        try append(historyKey, history)
        data.append(0x7d)
        return data
    }
}

public enum LLMDecision: Equatable {
    case forward(path: String, body: Data, rewrittenModel: String?)
    case reject(status: Int, message: String)
}

public struct LLMPolicy {
    public static let allowedPaths: Set<String> = ["chat/completions", "embeddings", "models", "generation", "key"]

    public let defaultModel: String
    public let allowedModels: Set<String>
    public let maxTokens: Int
    public let effort: String
    public let provider: String
    public let lanes: [AgentLane: LaneRoute]
    public let customEffort: Bool

    public struct LaneRoute: Equatable {
        public let model: String
        public let effort: String

        public init(model: String, effort: String) {
            self.model = model
            self.effort = effort
        }
    }

    public init(defaultModel: String, allowedModels: [String], maxTokens: Int, effort: String = "", provider: String = "", lanes: [AgentLane: LaneRoute] = [:], customEffort: Bool = false) {
        self.defaultModel = defaultModel
        self.allowedModels = Set(allowedModels + [defaultModel] + lanes.values.map(\.model))
        self.maxTokens = maxTokens
        self.effort = effort
        self.provider = provider
        self.lanes = lanes
        self.customEffort = customEffort
    }

    public static func lanes(_ config: HarnessConfig) -> [AgentLane: LaneRoute] {
        var routes: [AgentLane: LaneRoute] = [:]
        for lane in AgentLane.allCases {
            let route = config.lane(lane)
            routes[lane] = LaneRoute(model: route.model, effort: route.effort)
        }
        return routes
    }

    static func wantsResponses(provider: String, model: String, api: CustomLLMEndpoint.API = .auto) -> Bool {
        if LLMProviders.isCustomId(provider) {
            switch api {
            case .chat: return false
            case .responses: return true
            case .auto: break
            }
        } else if provider != "openai" {
            return false
        }
        let name = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        return name.hasPrefix("gpt-6")
    }

    static func wantsCompletionTokens(provider: String, model: String) -> Bool {
        guard provider == "openai" || LLMProviders.isCustomId(provider) else { return false }
        let name = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        return ["gpt-5", "gpt-6", "o1", "o3", "o4"].contains { name.hasPrefix($0) }
    }

    static func applyEffort(_ effort: String, provider: String, maxTokens: Int, efforts: ModelEfforts? = nil, customEffort: Bool = false, to object: inout [String: Any]) {
        if let efforts, efforts.levels.isEmpty, ["openai", "xai"].contains(provider) {
            object.removeValue(forKey: "reasoning_effort")
        }
        if let efforts, !efforts.levels.isEmpty, let sent = object["reasoning_effort"] as? String, !efforts.ids.contains(sent) {
            object["reasoning_effort"] = ModelEffortCatalog.resolve(sent, efforts: efforts)
        }
        let isCustom = LLMProviders.isCustomId(provider)
        if isCustom, !customEffort {
            object.removeValue(forKey: "reasoning_effort")
            object.removeValue(forKey: "reasoning")
            return
        }
        let custom = customEffort && isCustom
        let effort = custom ? LLMPolicy.customEffort(effort, efforts: efforts) : ModelEffortCatalog.resolve(effort, efforts: efforts)
        guard !effort.isEmpty else {
            return
        }
        switch provider {
        case "openrouter":
            object["reasoning"] = ["effort": effort]
        case "openai", "xai", "chatgpt":
            object["reasoning_effort"] = effort
        case "anthropic":
            if let efforts, !efforts.thinkingBudget {
                object["output_config"] = ["effort": effort]
                return
            }
            guard effort != "low" else {
                object.removeValue(forKey: "thinking")
                return
            }
            let budget = min(effort == "medium" ? 4000 : 12000, maxTokens - 1024)
            if budget >= 1024 {
                object["thinking"] = ["type": "enabled", "budget_tokens": budget]
                object.removeValue(forKey: "temperature")
            }
        default:
            if custom {
                object["reasoning_effort"] = effort
            }
        }
    }

    static func customEffort(_ requested: String, efforts: ModelEfforts?) -> String {
        if let efforts, !efforts.levels.isEmpty {
            return ModelEffortCatalog.resolve(requested, efforts: efforts)
        }
        switch requested {
        case "low", "medium", "high": return requested
        case "minimal": return "low"
        case "xhigh", "max": return "high"
        default: return ""
        }
    }

    static func raisesDisabledReasoning(_ efforts: ModelEfforts?, requested: String) -> Bool {
        guard let efforts, !efforts.levels.isEmpty else {
            return true
        }
        return !efforts.ids.contains(requested)
    }

    static func disablesReasoning(_ value: Any?) -> Bool {
        guard let reasoning = value as? [String: Any] else {
            return false
        }
        return reasoning["enabled"] as? Bool == false || reasoning["exclude"] as? Bool == true && reasoning["effort"] == nil || ["none", "minimal"].contains(reasoning["effort"] as? String ?? "") || (reasoning["max_tokens"] as? NSNumber)?.intValue == 0
    }

    public static let designRoute = "harness-design"

    static func definedName(_ tool: Any) -> String? {
        guard let definition = tool as? [String: Any] else {
            return nil
        }
        return (definition["function"] as? [String: Any])?["name"] as? String ?? definition["name"] as? String
    }

    static func dropRetiredTools(_ object: inout [String: Any]) {
        guard let tools = object["tools"] as? [Any] else {
            return
        }
        let kept = tools.filter { tool in
            definedName(tool).map { !GuestGuardPlugin.retiredToolNames.contains($0) } ?? true
        }
        guard kept.count != tools.count else {
            return
        }
        if kept.isEmpty {
            object.removeValue(forKey: "tools")
        } else {
            object["tools"] = kept
        }
    }

    static func isForwardableQuery(_ query: String) -> Bool {
        guard query.utf8.count <= 2048 else {
            return false
        }
        return URLComponents(string: "http://host/?" + query)?.percentEncodedQuery == query
    }

    static func decodedUpstreamPath(_ raw: String) -> String? {
        let rawBytes = Array(raw.utf8)
        guard !rawBytes.isEmpty, rawBytes.count <= 512, rawBytes.allSatisfy({ allowedRawByte($0) }) else {
            return nil
        }
        let rawSegments = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard rawSegments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        guard let decoded = raw.removingPercentEncoding, !decoded.contains("%") else {
            return nil
        }
        guard decoded.utf8.allSatisfy({ (0x21...0x7e).contains($0) && $0 != 0x5c && $0 != 0x3f && $0 != 0x23 }) else {
            return nil
        }
        let decodedSegments = decoded.split(separator: "/", omittingEmptySubsequences: false)
        guard decodedSegments.count == rawSegments.count, !decoded.contains(".."),
              decodedSegments.allSatisfy({ !$0.isEmpty && $0 != "." }) else {
            return nil
        }
        return decoded
    }

    private static func allowedRawByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5a, 0x61...0x7a: return true
        case UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"), UInt8(ascii: "!"), UInt8(ascii: "$"),
             UInt8(ascii: "&"), UInt8(ascii: "'"), UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "*"), UInt8(ascii: "+"),
             UInt8(ascii: ","), UInt8(ascii: "="), UInt8(ascii: ":"), UInt8(ascii: "@"), UInt8(ascii: "%"), UInt8(ascii: "/"):
            return true
        default: return false
        }
    }

    private func isAllowed(_ path: String) -> Bool {
        LLMPolicy.allowedPaths.contains(where: { path == $0 || path.hasPrefix($0 + "/") })
    }

    public func decide(path: String, method: String, body: Data, efforts: (String) -> ModelEfforts? = { _ in nil }, design: () -> String? = { nil }) -> LLMDecision {
        guard path.hasPrefix("/llm/v1/") else {
            return .reject(status: 404, message: "unknown llm route")
        }
        let upstreamPath = String(path.dropFirst("/llm/v1/".count))
        guard let decodedPath = LLMPolicy.decodedUpstreamPath(upstreamPath),
              isAllowed(upstreamPath), isAllowed(decodedPath),
              provider != "chatgpt" || (["chat/completions", "models"].contains(upstreamPath) && upstreamPath == decodedPath) else {
            return .reject(status: 403, message: "llm endpoint \(upstreamPath) is not allowed by the harness")
        }
        guard method == "POST", upstreamPath == "chat/completions" else {
            return .forward(path: upstreamPath, body: body, rewrittenModel: nil)
        }
        guard var object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return .reject(status: 400, message: "request body is not a json object")
        }
        LLMPolicy.dropRetiredTools(&object)
        var rewrittenModel: String?
        let requested = object["model"] as? String ?? ""
        let designing = requested == LLMPolicy.designRoute
        let lane = designing ? nil : AgentLane.route(requested).flatMap { lanes[$0] }
        if designing {
            object["model"] = design() ?? lanes[.fast]?.model ?? defaultModel
        } else if let lane {
            object["model"] = lane.model
        } else if !allowedModels.contains(requested) {
            object["model"] = defaultModel
            rewrittenModel = requested
        }
        for key in ["max_tokens", "max_completion_tokens"] {
            guard let limit = object[key] else {
                continue
            }
            if let value = (limit as? NSNumber)?.intValue {
                if value > maxTokens {
                    object[key] = maxTokens
                }
            } else {
                object.removeValue(forKey: key)
            }
        }
        if object["max_tokens"] == nil && object["max_completion_tokens"] == nil {
            object["max_tokens"] = maxTokens
        }
        if LLMPolicy.wantsCompletionTokens(provider: provider, model: object["model"] as? String ?? ""), let limit = object.removeValue(forKey: "max_tokens") {
            object["max_completion_tokens"] = object["max_completion_tokens"] ?? limit
        }
        let modelEfforts = efforts(object["model"] as? String ?? "")
        let lowest = modelEfforts?.ids.first ?? "low"
        let sentEffort = (object["reasoning"] as? [String: Any])?["effort"] as? String ?? object["reasoning_effort"] as? String ?? "none"
        if provider == "openrouter", LLMPolicy.disablesReasoning(object["reasoning"]) || ["none", "minimal"].contains(object["reasoning_effort"] as? String ?? ""), LLMPolicy.raisesDisabledReasoning(modelEfforts, requested: sentEffort) {
            object.removeValue(forKey: "reasoning_effort")
            object["reasoning"] = ["effort": lowest]
        }
        if provider == "chatgpt", LLMPolicy.disablesReasoning(object["reasoning"]) || ["none", "minimal"].contains(object["reasoning_effort"] as? String ?? "") {
            object.removeValue(forKey: "reasoning")
            object["reasoning_effort"] = LLMPolicy.raisesDisabledReasoning(modelEfforts, requested: sentEffort) ? lowest : sentEffort
        }
        let routeEffort = designing ? DesignModel.lowestEffort(modelEfforts) : lane?.effort
        LLMPolicy.applyEffort(routeEffort ?? effort, provider: provider, maxTokens: maxTokens, efforts: modelEfforts, customEffort: customEffort, to: &object)
        if provider == "openrouter" {
            if object["reasoning"] == nil, let requestedEffort = object["reasoning_effort"] as? String {
                object["reasoning"] = ["effort": requestedEffort]
            }
            object.removeValue(forKey: "reasoning_effort")
        }
        LLMRequestJSON.project(&object)
        guard let data = try? LLMRequestJSON.encode(object, historyKey: "messages") else {
            return .reject(status: 400, message: "could not encode completion request")
        }
        return .forward(path: upstreamPath, body: data, rewrittenModel: rewrittenModel)
    }
}

public final class UsageCounter {
    public static let unlimited = 0

    public static func isValid(limit: Int) -> Bool {
        return limit == unlimited || (10 ... 100_000).contains(limit)
    }

    public static func isLooser(_ limit: Int, than current: Int) -> Bool {
        if limit == unlimited {
            return current != unlimited
        }
        return current != unlimited && limit > current
    }

    public static func describe(limit: Int) -> String {
        return limit == unlimited ? "unlimited" : "\(limit)"
    }

    private let url: URL?
    private var limit: Int
    private let lock = NSLock()
    private var day: String
    private var count: Int

    public init(url: URL?, limit: Int, now: Date = Date()) {
        self.url = url
        self.limit = limit
        let today = UsageCounter.dayString(now)
        if let url, let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["day"] as? String == today {
            day = today
            count = object["count"] as? Int ?? 0
        } else {
            day = today
            count = 0
        }
    }

    public var currentLimit: Int {
        lock.lock()
        defer { lock.unlock() }
        return limit
    }

    public func updateLimit(_ value: Int) {
        lock.lock()
        limit = value
        lock.unlock()
    }

    public static func usedToday(url: URL, now: Date = Date()) -> Int {
        guard let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["day"] as? String == dayString(now) else {
            return 0
        }
        return object["count"] as? Int ?? 0
    }

    func usedToday(now: Date = Date()) -> Int {
        let today = UsageCounter.dayString(now)
        return lock.withLock { day == today ? count : 0 }
    }

    public func consume(now: Date = Date()) -> (allowed: Bool, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        let today = UsageCounter.dayString(now)
        if today != day {
            day = today
            count = 0
        }
        guard limit == UsageCounter.unlimited || count < limit else {
            return (false, count)
        }
        count += 1
        if let url, let data = try? JSONSerialization.data(withJSONObject: ["day": day, "count": count]) {
            try? data.write(to: url, options: .atomic)
        }
        return (true, count)
    }

    private static func dayString(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}
