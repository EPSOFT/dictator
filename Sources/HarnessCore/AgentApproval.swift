import Foundation

public struct AgentApproval: Equatable {
    public let runId: String
    public let requestId: String
    public let generation: Int?
    public let command: String
    public let description: String
    public let choices: [String]

    static let commandLimit = 600
    static let descriptionLimit = 300
    static let knownChoices: Set<String> = ["once", "session", "always", "deny"]

    public init(runId: String, requestId: String, generation: Int? = nil, command: String, description: String, choices: [String]) {
        self.runId = runId
        self.requestId = requestId
        self.generation = generation
        self.command = command
        self.description = description
        self.choices = choices
    }

    static func event(_ object: [String: Any]) -> [String: Any]? {
        guard let runId = object["run_id"] as? String, let requestId = object["request_id"] as? String, !requestId.isEmpty, requestId.utf8.count <= 256, AgentApproval.isRunId(runId) else {
            return nil
        }
        var event: [String: Any] = ["type": "approval", "run_id": runId, "request_id": requestId]
        if let generation = object["execution_generation"] as? Int {
            event["execution_generation"] = generation
        }
        event["command"] = String((object["command"] as? String ?? "").prefix(commandLimit))
        event["description"] = String((object["description"] as? String ?? "").prefix(descriptionLimit))
        let offered = (object["choices"] as? [String] ?? ["once", "deny"]).filter(knownChoices.contains)
        event["choices"] = offered.contains("deny") ? offered : offered + ["deny"]
        return event
    }

    init?(progress: [String: Any]) {
        guard progress["type"] as? String == "approval", let runId = progress["run_id"] as? String, let requestId = progress["request_id"] as? String else {
            return nil
        }
        self.init(runId: runId, requestId: requestId, generation: progress["execution_generation"] as? Int, command: progress["command"] as? String ?? "", description: progress["description"] as? String ?? "", choices: progress["choices"] as? [String] ?? ["once", "deny"])
    }

    static func isRunId(_ id: String) -> Bool {
        return !id.isEmpty && id.utf8.count <= 128 && id.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D || $0 == 0x5F }
    }

    public var alwaysChoice: String? {
        return choices.contains("always") ? "always" : choices.contains("session") ? "session" : nil
    }

    public func choice(for answer: ActionBroker.ApprovalAnswer) -> String {
        switch answer {
        case .allowed:
            return "once"
        case .alwaysAllowed:
            return alwaysChoice ?? "once"
        case .declined, .unanswered, .unavailable:
            return "deny"
        }
    }

    func answerBody(choice: String) -> Data {
        var body: [String: Any] = ["request_id": requestId, "choice": choices.contains(choice) ? choice : "deny"]
        if let generation {
            body["execution_generation"] = generation
        }
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }
}
