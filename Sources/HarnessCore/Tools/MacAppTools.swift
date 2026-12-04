import Foundation

public enum MacAppPlugin: String, CaseIterable {
    case reminders = "macreminders"
    case contacts = "maccontacts"
    case notes = "macnotes"

    public var name: String {
        let key = "service.\(rawValue).name"
        return CoreL10n.tr(key)
    }
    var connectMessage: String { CoreL10n.tr("macApp.connect", name) }

    public var privacyPane: String {
        switch self {
        case .reminders: return "Reminders"
        case .contacts: return "Contacts"
        case .notes: return "Automation"
        }
    }
}

public enum MacAppAccess {
    case undetermined, denied, granted, inactive
}

public enum MacAppStatus {
    case disconnected, denied, connected
}

protocol MacAppPermission {
    var access: MacAppAccess { get }
    func requestAccess(_ completion: @escaping (Error?) -> Void)
    func prepareForUse() throws
}

extension MacAppPermission {
    func prepareForUse() throws {}
}

enum MacToolEffect {
    case read, write, delete

    var annotations: [String: Bool] {
        ["readOnlyHint": self == .read, "destructiveHint": self == .delete]
    }
}

indirect enum MacToolField {
    case text(Int, empty: Bool = false)
    case integer(ClosedRange<Int>)
    case flag
    case choice([String])
    case array(MacToolField, Int)
    case object([String: MacToolField], required: [String])

    var schema: [String: Any] {
        switch self {
        case let .text(max, empty): return ["type": "string", "minLength": empty ? 0 : 1, "maxLength": max]
        case let .integer(range): return ["type": "integer", "minimum": range.lowerBound, "maximum": range.upperBound]
        case .flag: return ["type": "boolean"]
        case let .choice(values): return ["type": "string", "enum": values]
        case let .array(field, limit): return ["type": "array", "items": field.schema, "maxItems": limit]
        case let .object(fields, required): return ["type": "object", "properties": fields.mapValues(\.schema), "required": required, "additionalProperties": false]
        }
    }

    func validate(_ value: Any, key: String) throws {
        let valid: Bool
        switch self {
        case let .text(max, empty):
            valid = (value as? String).map { $0.utf8.count <= max && (empty || !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) && !$0.utf8.contains(0) } == true
        case let .integer(range):
            valid = (value as? NSNumber).map { CFGetTypeID($0) != CFBooleanGetTypeID() && range.contains($0.intValue) && Double($0.intValue) == $0.doubleValue } == true
        case .flag:
            valid = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true
        case let .choice(values): valid = (value as? String).map(values.contains) == true
        case let .array(field, limit):
            guard let items = value as? [Any], items.count <= limit else { throw Self.invalid(key) }
            for item in items { try field.validate(item, key: key) }
            return
        case let .object(fields, required):
            guard let object = value as? [String: Any] else { throw Self.invalid(key) }
            for name in required where object[name] == nil { throw Self.invalid(name) }
            for (name, item) in object {
                guard let field = fields[name] else { throw Self.invalid(name) }
                try field.validate(item, key: name)
            }
            return
        }
        guard valid else { throw Self.invalid(key) }
    }

    static func invalid(_ field: String) -> HarnessFailure {
        HarnessFailure(CoreL10n.message("macApp.invalid", String(field.prefix(80))))
    }
}

struct MacAppTool {
    let name: String
    let description: String
    let effect: MacToolEffect
    let fields: [String: MacToolField]
    let required: [String]

    init(_ name: String, _ description: String, _ effect: MacToolEffect, _ fields: [String: MacToolField] = [:], required: [String] = []) {
        self.name = name
        self.description = description
        self.effect = effect
        self.fields = fields
        self.required = required
    }

    var input: MacToolField { .object(fields, required: required) }
    var schema: [String: Any] {
        ["name": name, "description": description, "inputSchema": input.schema, "annotations": effect.annotations, "rule": effect == .read ? "allow" : "confirm"]
    }
}

struct MacAppOperation {
    var preview: String = ""
    let perform: () throws -> [String: Any]
}

protocol MacAppService {
    var plugin: MacAppPlugin { get }
    var permission: MacAppPermission { get }
    var tools: [MacAppTool] { get }
    func prepare(_ tool: String, _ arguments: ToolArguments) throws -> MacAppOperation
}

final class MacAppTools {
    let service: MacAppService
    let connection: () -> Date?
    let confirm: (MacConfirmation) -> Bool

    init(service: MacAppService, connection: @escaping () -> Date?, confirm: @escaping (MacConfirmation) -> Bool) {
        self.service = service
        self.connection = connection
        self.confirm = confirm
    }

    var status: MacAppStatus {
        switch service.permission.access {
        case .denied: return .denied
        case .undetermined: return .disconnected
        case .granted, .inactive: return connection() == nil ? .disconnected : .connected
        }
    }

    var catalogEntry: [String: Any]? {
        guard status == .connected else { return nil }
        return ["id": service.plugin.rawValue, "name": service.plugin.name, "enabled": true, "tools": service.tools.map(\.schema)]
    }

    func call(_ name: String, _ arguments: ToolArguments) -> ToolReply {
        do {
            guard let initial = connection() else { throw HarnessFailure(service.plugin.connectMessage) }
            try service.permission.prepareForUse()
            guard service.permission.access == .granted else { throw HarnessFailure(service.plugin.connectMessage) }
            guard let tool = service.tools.first(where: { $0.name == name }) else { throw MacToolField.invalid("tool") }
            try tool.input.validate(arguments.object, key: "arguments")
            let operation = try service.prepare(name, arguments)
            if tool.effect != .read {
                let key = "macApp.\(name)"
                let title = CoreL10n.tr(key)
                guard confirm(MacConfirmation(script: name, title: title, text: operation.preview, remembers: false)) else {
                    throw HarnessFailure(CoreL10n.message("diagnostic.script.declined"))
                }
            }
            guard connection() == initial, service.permission.access == .granted else { throw HarnessFailure(service.plugin.connectMessage) }
            return .ok(try operation.perform())
        } catch {
            return .fail(HarnessFailure(error).message)
        }
    }

    static func preview(_ fields: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    static func bounded(_ text: String, _ limit: Int) -> String {
        let prefix = text.utf8.prefix(limit)
        var end = prefix.endIndex
        while end > prefix.startIndex, let byte = text.utf8[end...].first, byte & 0xc0 == 0x80 {
            end = text.utf8.index(before: end)
        }
        return String(decoding: prefix[..<end], as: UTF8.self)
    }

    static func page<Row>(_ rows: [Row], _ arguments: ToolArguments, json: (Row) -> [String: Any]) throws -> [String: Any] {
        guard let offset = Int(arguments.optionalString("page_token") ?? "0"), (0...rows.count).contains(offset) else { throw MacToolField.invalid("page_token") }
        let items = rows.dropFirst(offset).prefix(25)
        var page: [String: Any] = ["items": items.map(json)]
        if items.endIndex < rows.count { page["nextPageToken"] = String(items.endIndex) }
        return page
    }
}
