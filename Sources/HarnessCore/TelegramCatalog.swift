import Foundation

public enum TelegramCatalog {
    public struct Tool {
        public let name: String
        public let group: String
        public let title: String
        public let subtitle: String
        public let rule: String
        public let description: String
        public let parameters: [String: Any]
        public let required: [String]

        public var localizedTitle: String {
            let key = "telegram.tool.\(name).title"
            let value = CoreL10n.tr(key)
            return value == key ? title : value
        }

        public var localizedSubtitle: String {
            let key = "telegram.tool.\(name).subtitle"
            let value = CoreL10n.tr(key)
            return value == key ? subtitle : value
        }
    }

    public static let fileName = "telegram-tools.json"

    public static var candidates: [URL] {
        var urls: [URL] = []
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment["AGENT_HARNESS_TELEGRAM_TOOLS"], !value.isEmpty {
            urls.append(URL(fileURLWithPath: value))
        }
        #endif
        if let resources = Bundle.main.resourceURL {
            urls.append(resources.appendingPathComponent(fileName))
        }
        if let executable = Bundle.main.executableURL {
            urls.append(executable.deletingLastPathComponent().appendingPathComponent(fileName))
        }
        let source = URL(fileURLWithPath: #filePath)
        urls.append(source.deletingLastPathComponent().appendingPathComponent("../../Packages/LocalAgent/Sources/LocalAgent/Resources/\(fileName)").standardizedFileURL)
        urls.append(source.deletingLastPathComponent().appendingPathComponent("../../Resources/\(fileName)").standardizedFileURL)
        return urls
    }

    public static let object: [String: Any] = {
        for url in candidates {
            if let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["tools"] is [[String: Any]] {
                return object
            }
        }
        return ["tools": []]
    }()

    private static let developerOnlyTools: Set<String> = ["loom_demo"]

    public static let tools: [Tool] = {
        let shared = object["shared"] as? [String: Any] ?? [:]
        return DesignTools.withFallbacks(object["tools"] as? [[String: Any]] ?? []).compactMap { tool in
            guard let name = tool["name"] as? String, !developerOnlyTools.contains(name), let rule = tool["rule"] as? String else {
                return nil
            }
            var parameters: [String: Any] = [:]
            for (key, value) in tool["parameters"] as? [String: Any] ?? [:] {
                if let reference = value as? String, reference.hasPrefix("@") {
                    parameters[key] = shared[String(reference.dropFirst())] ?? ["type": "string"]
                } else {
                    parameters[key] = value
                }
            }
            return Tool(name: name, group: tool["group"] as? String ?? "", title: tool["title"] as? String ?? name, subtitle: tool["subtitle"] as? String ?? "", rule: rule, description: tool["description"] as? String ?? "", parameters: parameters, required: tool["required"] as? [String] ?? [])
        }
    }()

    public static var groups: [(id: String, title: String)] {
        return (object["groups"] as? [[String: String]] ?? []).compactMap { group in
            guard let id = group["id"], let title = group["title"] else {
                return nil
            }
            return (id, title)
        }
    }

    public static var defaultRules: [String: String] {
        return Dictionary(uniqueKeysWithValues: tools.map { ($0.name, $0.rule) })
    }

    private static let chatReads: Set<String> = ["read_messages", "get_messages", "search_messages", "message_context", "chat_info"]

    public static let mcpTools = tools.map { tool in
        var description = tool.description
        if chatReads.contains(tool.name) {
            description += " For a specific chat, pass its title, @username or id. Check the returned chat title, id and type against the user's request before using the result. If unsure, use search_chats and ask which chat they mean."
        }
        return ToolCatalog.tool(tool.name, description, tool.parameters, required: tool.required)
    }

    public static func tool(_ name: String) -> Tool? {
        return tools.first { $0.name == name }
    }
}
