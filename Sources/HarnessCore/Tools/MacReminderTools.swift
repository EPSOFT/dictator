import Foundation

struct MacReminderTools: MacAppService {
    let plugin = MacAppPlugin.reminders
    let store: MacReminderStore
    var permission: MacAppPermission { store }

    let tools: [MacAppTool] = {
        let id = MacToolField.text(1024)
        let page = MacToolField.text(12)
        let fields = EventKitSchedule.fields.merging(["title": .text(512), "notes": .text(8192, empty: true), "due": .text(64, empty: true), "priority": .integer(0...9), "list_id": id]) { _, value in value }
        return [
            MacAppTool("reminders_list_lists", "List reminder lists and their IDs.", .read, ["page_token": page]),
            MacAppTool("reminders_list", "Find reminders by list, completion, text, and inclusive due_from / exclusive due_before. Dates are YYYY-MM-DD or RFC 3339.", .read, ["list_id": id, "completed": .flag, "text": .text(512), "due_from": .text(64), "due_before": .text(64), "page_token": page]),
            MacAppTool("reminders_create", "Create a reminder. Due accepts a date or timestamp. Alarms use at or minutes_before. Recurrence uses frequency and optional interval, count or until.", .write, fields, required: ["title"]),
            MacAppTool("reminders_update", "Edit the listed reminder. Use completed to complete or reopen it, list_id to move it, an empty due or alarms to clear them, and frequency none to stop recurrence.", .write, fields.merging(["reminder_id": id, "completed": .flag]) { _, value in value }, required: ["reminder_id"]),
            MacAppTool("reminders_delete", "Delete the listed reminder after approval.", .delete, ["reminder_id": id], required: ["reminder_id"])
        ]
    }()

    func prepare(_ tool: String, _ args: ToolArguments) throws -> MacAppOperation {
        let lists = store.lists()
        let listID = args.optionalString("list_id")
        let list = lists.first { $0.id == listID }
        guard listID == nil || list != nil else { throw MacToolField.invalid("list_id") }
        switch tool {
        case "reminders_list_lists":
            return MacAppOperation { try MacAppTools.page(lists.sorted { $0.id < $1.id }, args, json: \.json) }
        case "reminders_list":
            let start = try args.optionalString("due_from").map(MacReminder.date)?.date
            let end = try args.optionalString("due_before").map(MacReminder.date)?.date
            if let start, let end, start >= end { throw MacToolField.invalid("due_before") }
            return MacAppOperation {
                let items = try store.reminders(in: listID).filter { item in
                    if let state = args.bool("completed"), state != item.completed { return false }
                    if let start, item.due?.date.map({ $0 >= start }) != true { return false }
                    if let end, item.due?.date.map({ $0 < end }) != true { return false }
                    guard let query = args.optionalString("text") else { return true }
                    return item.title.localizedCaseInsensitiveContains(query) || item.notes.localizedCaseInsensitiveContains(query)
                }.sorted { ($0.id ?? "") < ($1.id ?? "") }
                return try MacAppTools.page(items, args, json: \.json)
            }
        default:
            let original = try args.optionalString("reminder_id").map(store.reminder)
            let source = lists.first { $0.id == original?.list }
            guard original == nil || source?.writable == true else { throw MacToolField.invalid("reminder_id") }
            guard let target = list ?? source ?? lists.first(where: \.primary), target.writable else { throw MacToolField.invalid("list_id") }
            var preview = [source?.name, target.name == source?.name ? nil : target.name, original?.title].compactMap { $0 }.map { MacAppTools.bounded($0, 1024) }
            if tool == "reminders_delete", let original {
                return MacAppOperation(preview: preview.joined(separator: "\n")) {
                    try store.delete(original)
                    return ["deleted": true]
                }
            }
            var value = original ?? MacReminder(list: target.id, title: "")
            value.list = target.id
            if let title = args.optionalString("title") { value.title = title }
            if let notes = args.optionalString("notes") { value.notes = notes }
            if let due = args.optionalString("due") { value.due = due.isEmpty ? nil : try MacReminder.date(due) }
            if let priority = args.int("priority") { value.priority = priority }
            if let completed = args.bool("completed") { value.completed = completed }
            let schedule = try EventKitSchedule.parse(args)
            if value.due == nil, schedule.requiresDate { throw MacToolField.invalid("due") }
            guard original != value || schedule != EventKitSchedule() else { throw MacToolField.invalid("reminders_update") }
            preview.append(try MacAppTools.preview(args.object.filter { !["reminder_id", "list_id"].contains($0.key) }))
            return MacAppOperation(preview: preview.joined(separator: "\n")) {
                try store.save(value, replacing: original, schedule: schedule).json
            }
        }
    }
}
