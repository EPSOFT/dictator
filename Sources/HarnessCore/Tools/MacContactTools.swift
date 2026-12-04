import Foundation

struct MacContactTools: MacAppService {
    let plugin = MacAppPlugin.contacts
    let store: MacContactStore
    var permission: MacAppPermission { store }

    let tools: [MacAppTool] = {
        let id = MacToolField.text(1024)
        let page = MacToolField.text(12)
        let text = MacToolField.text(512, empty: true)
        let values = MacToolField.array(.object(["label": text, "value": .text(512)], required: ["value"]), 20)
        let address = Dictionary(uniqueKeysWithValues: (MacContact.addressKeys + ["label"]).map { ($0, text) })
        var fields = Dictionary(uniqueKeysWithValues: MacContact.nameKeys.map { ($0, text) })
        fields["birthday"] = .text(10, empty: true)
        fields["phones"] = values
        fields["emails"] = values
        fields["addresses"] = .array(.object(address, required: []), 20)
        return [
            MacAppTool("contacts_search", "Search by name, email, organization or phone number. Use contacts_get for details.", .read, ["query": .text(512), "page_token": page], required: ["query"]),
            MacAppTool("contacts_get", "Get a contact by contact_id.", .read, ["contact_id": id], required: ["contact_id"]),
            MacAppTool("contacts_list_groups", "List contact groups on this Mac.", .read, ["page_token": page]),
            MacAppTool("contacts_create", "Create a contact. Birthday accepts YYYY-MM-DD or --MM-DD. Phones, emails and addresses accept arrays with optional labels.", .write, fields),
            MacAppTool("contacts_update", "Update supplied fields. Each supplied array replaces the corresponding collection. Empty arrays or strings clear fields.", .write, fields.merging(["contact_id": id]) { _, value in value }, required: ["contact_id"]),
            MacAppTool("contacts_delete", "Delete one listed contact after confirmation on the Mac.", .delete, ["contact_id": id], required: ["contact_id"])
        ]
    }()

    func prepare(_ tool: String, _ args: ToolArguments) throws -> MacAppOperation {
        switch tool {
        case "contacts_search":
            return MacAppOperation {
                let rows = try store.search(args.trimmed("query")).sorted { ($0.display, $0.id ?? "") < ($1.display, $1.id ?? "") }
                return try MacAppTools.page(rows, args, json: \.summary)
            }
        case "contacts_list_groups":
            return MacAppOperation {
                let groups = try store.groups().sorted { $0.id < $1.id }
                return try MacAppTools.page(groups, args) { ["id": $0.id, "name": MacAppTools.bounded($0.name, 512)] }
            }
        case "contacts_get":
            return MacAppOperation { try store.get(args.string("contact_id")).json }
        default:
            let original = try args.optionalString("contact_id").map(store.get)
            let identity = original.map { MacAppTools.bounded($0.display, 512) + "\n" + ($0.id ?? "") } ?? ""
            if tool == "contacts_delete", let original {
                return MacAppOperation(preview: identity) {
                    try store.delete(original)
                    return ["deleted": true]
                }
            }
            var value = original ?? MacContact()
            for key in MacContact.nameKeys where args[key] != nil { value.names[key] = args.string(key) }
            if let phones = args["phones"] as? [[String: String]] { value.phones = phones }
            if let emails = args["emails"] as? [[String: String]] { value.emails = emails }
            if let addresses = args["addresses"] as? [[String: String]] {
                guard addresses.allSatisfy({ address in MacContact.addressKeys.contains { !(address[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }) else { throw MacToolField.invalid("addresses") }
                value.addresses = addresses
            }
            if let date = args.optionalString("birthday") { value.birthday = try MacContact.parseBirthday(date) }
            guard original != value, original != nil || !value.display.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MacToolField.invalid(tool) }
            let fields = args.object.filter { $0.key != "contact_id" }
            let preview = [identity, try MacAppTools.preview(fields)].filter { !$0.isEmpty }.joined(separator: "\n")
            return MacAppOperation(preview: preview) { try store.save(value, replacing: original).json }
        }
    }
}
