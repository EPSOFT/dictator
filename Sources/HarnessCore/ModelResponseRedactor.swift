import Foundation

struct SecretRedactionPatterns {
    typealias Entry = (needle: Data, replacement: Data)
    private let byFirstByte: [UInt8: [Entry]]

    init(entries: [Entry]) {
        let longestFirst = entries.sorted { $0.needle.count > $1.needle.count }
        byFirstByte = Dictionary(grouping: longestFirst) { $0.needle[$0.needle.startIndex] }
    }

    func take(from pending: inout Data, final: Bool) -> Data {
        var output = Data()
        var cursor = pending.startIndex
        var literalStart = cursor
        scan: while cursor < pending.endIndex {
            if let candidates = byFirstByte[pending[cursor]] {
                let rest = pending[cursor...]
                for (needle, replacement) in candidates {
                    if !final && rest.count < needle.count && needle.starts(with: rest) {
                        break scan
                    }
                    if rest.starts(with: needle) {
                        output.append(pending[literalStart..<cursor])
                        output.append(replacement)
                        cursor += needle.count
                        literalStart = cursor
                        continue scan
                    }
                }
            }
            cursor += 1
        }
        output.append(pending[literalStart..<cursor])
        pending = Data(pending[cursor...])
        return output
    }
}

final class ModelResponseRedactor {
    private let patterns: SecretRedactionPatterns
    private var pending = Data()
    private var event = Data()
    private var lineStart = 0
    private var afterCR = false
    private var tails: [Field: Data] = [:]
    private var envelope: [String: Any] = [:]
    private var ended = false
    var eventStream = false

    private struct Field: Hashable {
        let choice: Int
        let key: String
        var index: Int?
        var detail: String?
    }

    init(patterns: SecretRedactionPatterns) {
        self.patterns = patterns
    }

    func feed(_ data: Data) -> Data {
        guard eventStream else {
            pending.append(data)
            return patterns.take(from: &pending, final: false)
        }
        guard !ended else { return Data() }
        var output = Data()
        var start = data.startIndex
        while start < data.endIndex {
            if afterCR {
                afterCR = false
                if data[start] == 10 {
                    start += 1
                    continue
                }
            }
            let newline = data[start...].firstIndex { $0 == 10 || $0 == 13 }
            let end = newline ?? data.endIndex
            guard event.count + (end - start) < ResponsesStreamTranslator.pendingLimit else {
                ended = true
                event.removeAll()
                tails.removeAll()
                output.append(ResponsesStreamTranslator.sse(["error": ["message": CoreL10n.tr("modelResponse.eventTooLarge"), "code": "response_too_large"]]))
                output.append(Data("data: [DONE]\n\n".utf8))
                break
            }
            event.append(data[start..<end])
            guard let newline else { break }
            if event.count == lineStart {
                output.append(processEvent(event))
                event.removeAll(keepingCapacity: true)
            } else {
                event.append(10)
            }
            lineStart = event.count
            afterCR = data[newline] == 13
            start = newline + 1
        }
        return output
    }

    func finish() -> Data {
        guard eventStream else { return patterns.take(from: &pending, final: true) }
        var output = event.isEmpty ? Data() : processEvent(event)
        output.append(flush())
        return output
    }

    private func redact(_ data: Data) -> Data {
        var bytes = data
        return patterns.take(from: &bytes, final: true)
    }

    private func processEvent(_ data: Data) -> Data {
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        let payload = lines.filter { $0.hasPrefix("data:") }.map { $0.dropFirst(5) }.joined(separator: "\n")
        let original = data + Data((data.last == 10 ? "\n" : "\n\n").utf8)
        guard var object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any],
              var choices = object["choices"] as? [[String: Any]] else {
            let done = payload.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]"
            return (done ? flush() : Data()) + redact(original)
        }
        envelope = object.filter { ["id", "object", "created", "model", "system_fingerprint"].contains($0.key) }
        var before = Data()
        for index in choices.indices {
            let choice = choices[index]["index"] as? Int ?? index
            let final = choices[index]["finish_reason"] is String
            if var delta = choices[index]["delta"] as? [String: Any] {
                for key in ["content", "reasoning", "reasoning_content", "refusal"] {
                    if let text = delta[key] as? String {
                        delta[key] = fragment(text, field: Field(choice: choice, key: key), final: final)
                    }
                }
                if var parts = delta["content"] as? [[String: Any]] {
                    for i in parts.indices {
                        if let text = parts[i]["text"] as? String {
                            parts[i]["text"] = fragment(text, field: Field(choice: choice, key: "content"), final: final && i == parts.indices.last)
                        }
                    }
                    delta["content"] = parts
                }
                if var details = delta["reasoning_details"] as? [[String: Any]] {
                    for i in details.indices {
                        for key in ["text", "summary"] {
                            if let text = details[i][key] as? String {
                                let field = Field(choice: choice, key: "reasoning_details", index: details[i]["index"] as? Int ?? i, detail: key)
                                details[i][key] = fragment(text, field: field, final: final)
                            }
                        }
                    }
                    delta["reasoning_details"] = details
                }
                if var calls = delta["tool_calls"] as? [[String: Any]] {
                    for i in calls.indices {
                        if var function = calls[i]["function"] as? [String: Any], let text = function["arguments"] as? String {
                            function["arguments"] = fragment(text, field: Field(choice: choice, key: "tool_calls", index: calls[i]["index"] as? Int ?? i), final: final)
                            calls[i]["function"] = function
                        }
                    }
                    delta["tool_calls"] = calls
                }
                if var function = delta["function_call"] as? [String: Any], let text = function["arguments"] as? String {
                    function["arguments"] = fragment(text, field: Field(choice: choice, key: "function_call"), final: final)
                    delta["function_call"] = function
                }
                choices[index]["delta"] = delta
            }
            if final {
                before.append(flush(choice: choice))
            }
        }
        object["choices"] = choices
        for line in lines where !line.hasPrefix("data:") {
            before.append(redact(Data(line.utf8)))
            before.append(10)
        }
        return before + redact(ResponsesStreamTranslator.sse(object))
    }

    private func fragment(_ text: String, field: Field, final: Bool) -> String {
        var bytes = tails[field] ?? Data()
        bytes.append(contentsOf: text.utf8)
        let result = patterns.take(from: &bytes, final: final)
        tails[field] = bytes.isEmpty ? nil : bytes
        return String(decoding: result, as: UTF8.self)
    }

    private func flush(choice: Int? = nil) -> Data {
        var output = Data()
        for (field, bytes) in tails where choice == nil || choice == field.choice {
            let text = String(decoding: redact(bytes), as: UTF8.self)
            let value: Any
            if let key = field.detail, let index = field.index {
                value = [["index": index, "type": "reasoning." + key, key: text]]
            } else if let tool = field.index {
                value = [["index": tool, "function": ["arguments": text]]]
            } else if field.key == "function_call" {
                value = ["arguments": text]
            } else {
                value = text
            }
            var object = envelope
            object["choices"] = [["index": field.choice, "delta": [field.key: value], "finish_reason": NSNull()]]
            output.append(redact(ResponsesStreamTranslator.sse(object)))
            tails[field] = nil
        }
        return output
    }
}
