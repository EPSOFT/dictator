import Foundation

struct ToolTurnSnapshot {
    let user: String
    let messages: ArraySlice<[String: Any]>
    let outputs: [String: String]
    let tools: [[String: Any]]

    init?(_ body: Data) {
        guard let chat = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let messages = chat["messages"] as? [[String: Any]],
              let index = messages.lastIndex(where: { $0["role"] as? String == "user" }) else {
            return nil
        }
        user = ToolIO.text(messages[index]["content"])
        self.messages = messages[(index + 1)...]
        tools = chat["tools"] as? [[String: Any]] ?? []

        var outputs: [String: String] = [:]
        for message in self.messages where message["role"] as? String == "tool" {
            if let id = message["tool_call_id"] as? String {
                outputs[id] = ToolIO.text(message["content"])
            }
        }
        self.outputs = outputs
    }
}
