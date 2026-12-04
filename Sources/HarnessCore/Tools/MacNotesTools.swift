import Foundation

struct MacNotesTools: MacAppService {
    let plugin = MacAppPlugin.notes
    let store: MacNoteStore
    var permission: MacAppPermission { store }
    let tools: [MacAppTool] = [
        MacAppTool("notes_list_folders", "List Notes folders and IDs. Continue with nextPageToken.", .read, ["page_token": .text(12)]),
        MacAppTool("notes_search", "Search titles and plain text. Protected notes are unavailable. Continue with nextPageToken even when a page has no matches.", .read, ["text": .text(512), "page_token": .text(12)], required: ["text"]),
        MacAppTool("notes_read", "Read a note as plain text, up to 16 KiB.", .read, ["note_id": .text(1024)], required: ["note_id"]),
        MacAppTool("notes_create", "Create a plain-text note in the selected folder.", .write, ["folder_id": .text(1024), "title": .text(512), "text": .text(16384, empty: true)], required: ["folder_id", "title", "text"]),
        MacAppTool("notes_append", "Add the text to the end of the selected note as a new paragraph. A note with attachments is refused.", .write, ["note_id": .text(1024), "text": .text(16384)], required: ["note_id", "text"])
    ]

    func prepare(_ tool: String, _ args: ToolArguments) throws -> MacAppOperation {
        let id = args.string("note_id")
        switch tool {
        case "notes_list_folders", "notes_search":
            let page = args.optionalString("page_token") ?? "0"
            guard let offset = Int(page), offset >= 0 else { throw MacToolField.invalid("page_token") }
            let search = tool == "notes_search"
            return MacAppOperation {
                let result = try store.run(search ? .search : .folders, arguments: search ? [String(offset), args.string("text")] : [String(offset)])
                let items = (result["items"] as? [[String: Any]] ?? []).prefix(25).compactMap { item -> [String: String]? in
                    guard let id = item["id"] as? String, id.utf8.count <= 1024, let name = item["name"] as? String else { return nil }
                    return [search ? "note_id" : "folder_id": id, "name": MacAppTools.bounded(name, 512)]
                }
                var response: [String: Any] = ["items": items, "unavailable": result["unavailable"] as? Int ?? 0]
                if let next = result["nextPageToken"] as? String, let index = Int(next), index > offset { response["nextPageToken"] = String(index) }
                return response
            }
        case "notes_read":
            return MacAppOperation {
                let result = try store.run(.read, arguments: [id])
                guard let text = result["text"] as? String else { throw HarnessFailure(CoreL10n.message("notes.unavailable")) }
                return ["note_id": id, "name": MacAppTools.bounded(result["name"] as? String ?? "", 512), "text": MacAppTools.bounded(text, 16384), "truncated": text.utf8.count > 16384 || result["truncated"] as? Bool == true]
            }
        case "notes_create":
            let folderID = args.string("folder_id")
            let folder = try store.run(.folder, arguments: [folderID])
            guard let target = folder["id"] as? String, !target.isEmpty, target.utf8.count <= 1024 else { throw HarnessFailure(CoreL10n.message("notes.unavailable")) }
            let title = args.string("title")
            let text = args.string("text")
            let preview = [MacAppTools.bounded(folder["name"] as? String ?? folderID, 512), title, text]
            return MacAppOperation(preview: preview.joined(separator: "\n")) {
                let result = try store.run(.create, arguments: [target, title, text])
                guard let created = result["id"] as? String, created.utf8.count <= 1024 else { return ["created": true] }
                return ["created": true, "note_id": created]
            }
        default:
            let note = try store.run(.inspect, arguments: [id])
            guard let revision = note["revision"] as? String, let attachments = note["attachments"] as? Int else { throw HarnessFailure(CoreL10n.message("notes.unavailable")) }
            guard attachments == 0 else { throw HarnessFailure(CoreL10n.message("notes.attachments")) }
            let text = args.string("text")
            let preview = [MacAppTools.bounded(note["name"] as? String ?? id, 512), text]
            return MacAppOperation(preview: preview.joined(separator: "\n")) {
                _ = try store.run(.append, arguments: [id, revision, text])
                return ["appended": true, "note_id": id]
            }
        }
    }
}
