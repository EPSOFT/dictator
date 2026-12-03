import Foundation

extension ToolCatalog {
    static let calendarTools: [[String: Any]] = {
        let calendar = ["type": "string", "description": "Calendar ID from calendar_list_calendars. Defaults to primary."]
        let event = ["type": "string", "description": "Google Calendar event ID from calendar_list_events."]
        let page = ["type": "string", "description": "Pass nextPageToken from the previous result to continue."]
        let timestamp = ["type": "string", "description": "RFC 3339 timestamp including a time zone."]
        let range = ["start": timestamp, "end": timestamp]
        let create = ["calendar_id": calendar, "title": ["type": "string"], "start": timestamp, "end": timestamp, "location": ["type": "string"], "description": ["type": "string"]]
        return [
            tool("calendar_list_calendars", "List the user's Google calendars and access roles.", ["page_token": page]),
            tool("calendar_list_events", "List Google Calendar events overlapping the range, including recurring instances and all-day events.", range.merging(["calendar_id": calendar, "page_token": page]) { current, _ in current }, required: ["start", "end"]),
            tool("calendar_create_event", "Create a timed Google Calendar event after confirmation on the Mac.", create, required: ["title", "start", "end"]),
            tool("calendar_update_event", "Change the specified fields of a Google Calendar event after confirmation on the Mac. To reschedule, provide both start and end.", create.merging(["event_id": event]) { current, _ in current }, required: ["event_id"]),
            tool("calendar_delete_event", "Delete a Google Calendar event after confirmation on the Mac.", ["calendar_id": calendar, "event_id": event], required: ["event_id"]),
            tool("calendar_find_free_time", "Find intervals free on every selected Google calendar within the range. Defaults to the primary calendar.", ["start": timestamp, "end": timestamp, "calendar_ids": ["type": "array", "items": ["type": "string"]]], required: ["start", "end"])
        ]
    }()

    static func calendarEntry(name: String, native: Bool) -> [String: Any] {
        let tools = calendarTools.map { schema in
            var entry = schema
            let tool = schema["name"] as? String ?? ""
            let edits = tool == "calendar_update_event" || tool == "calendar_delete_event"
            entry["rule"] = edits || tool == "calendar_create_event" ? "confirm" : "allow"
            if native, var description = schema["description"] as? String {
                description = description.replacingOccurrences(of: "Google Calendar", with: "Calendar").replacingOccurrences(of: "Google calendars", with: "calendars").replacingOccurrences(of: "Google calendar", with: "calendar")
                if edits { description += " Optional span: thisEvent (default) or futureEvents for this and later occurrences." }
                if tool == "calendar_create_event" || tool == "calendar_update_event" {
                    description += " For all-day events pass YYYY-MM-DD dates with an exclusive end. For timed events an optional time_zone can name an IANA zone."
                }
                entry["description"] = description
            }
            return entry
        }
        return ["id": GoogleCalendarTools.serverID, "name": name, "enabled": true, "tools": tools]
    }
}

final class GoogleCalendarTools: CalendarToolBackend {
    static let serverID = "google:calendar"

    var catalogEntry: [String: Any]? {
        guard api.account.isConfigured, api.account.isSignedIn else { return nil }
        return ToolCatalog.calendarEntry(name: "Google Calendar", native: false)
    }

    let api: GoogleCalendarAPI
    private let signIn: () -> Result<Void, HarnessFailure>
    private let confirm: (MacConfirmation) -> Bool

    init(api: GoogleCalendarAPI, signIn: @escaping () -> Result<Void, HarnessFailure>, confirm: @escaping (MacConfirmation) -> Bool) {
        self.api = api
        self.signIn = signIn
        self.confirm = confirm
    }

    func connect() -> ToolReply {
        let result = api.account.isSignedIn ? .success(()) : signIn()
        return .from(result) { ["id": "googlecalendar", "kind": "google", "name": "Google Calendar", "connected": true, "next": "Use mcp__macmcp__list_mac_tools to see the calendar tools, then mcp__macmcp__call_mac_tool with server \(Self.serverID)."] }
    }

    func call(_ tool: String, _ arguments: ToolArguments) -> ToolReply {
        do {
            guard api.account.isConfigured, api.account.isSignedIn else { throw HarnessFailure("Click Connect for Google Calendar in Dictator → Plugins.") }
            return .ok(try perform(tool, arguments))
        } catch {
            return .fail(HarnessFailure(error).message)
        }
    }

    private func perform(_ tool: String, _ arguments: ToolArguments) throws -> [String: Any] {
        let calendar = arguments.optionalString("calendar_id") ?? "primary"
        var path = ["calendars", calendar, "events"]
        let fields = "id,summary,start,end,location,description,status,htmlLink"
        var query = ["maxResults": "50"]
        query["pageToken"] = arguments.optionalString("page_token")
        switch tool {
        case "calendar_list_calendars":
            query["fields"] = "nextPageToken,items(id,summary,primary,timeZone,accessRole)"
            return try api.request("GET", path: ["users", "me", "calendarList"], query: query)
        case "calendar_list_events":
            _ = try GoogleCalendarAPI.range(arguments)
            query["timeMin"] = arguments.trimmed("start")
            query["timeMax"] = arguments.trimmed("end")
            query["singleEvents"] = "true"
            query["orderBy"] = "startTime"
            query["fields"] = "nextPageToken,timeZone,items(\(fields))"
            return try api.request("GET", path: path, query: query)
        case "calendar_find_free_time":
            return try api.freeTime(arguments)
        case "calendar_create_event", "calendar_update_event", "calendar_delete_event":
            if let span = arguments["span"], span as? String != "thisEvent" {
                throw HarnessFailure("Google Calendar can only change the selected occurrence. Choose the Mac Calendar connection to change future events.")
            }
            let create = tool == "calendar_create_event"
            let delete = tool == "calendar_delete_event"
            guard let credential = api.account.credentials, let connection = credential.connectedAt else {
                throw HarnessFailure(api.account.signInAgain)
            }
            var preview = [credential.email, calendar].compactMap { $0 }
            if !create {
                let id = arguments.trimmed("event_id")
                guard !id.isEmpty else { throw HarnessFailure("An event_id from calendar_list_events is required.") }
                path.append(id)
                preview.append(id)
            }
            var event: [String: Any] = [:]
            if !delete {
                if create || arguments["title"] != nil {
                    let title = arguments.trimmed("title")
                    guard !title.isEmpty else { throw HarnessFailure("The event needs a title.") }
                    event["summary"] = title
                    preview.append(title)
                }
                if create || arguments["start"] != nil || arguments["end"] != nil {
                    _ = try GoogleCalendarAPI.range(arguments)
                    for key in ["start", "end"] {
                        let value = arguments.trimmed(key)
                        event[key] = ["dateTime": value]
                        preview.append(value)
                    }
                }
                for key in ["location", "description"] {
                    if let value = arguments.optionalString(key) {
                        event[key] = value
                        preview.append("\(key): \(value)")
                    }
                }
                guard !event.isEmpty else { throw HarnessFailure("Specify the event fields to change.") }
            }
            let title = delete ? CoreL10n.tr("calendar.delete") : create ? CoreL10n.tr("calendar.create") : CoreL10n.tr("calendar.update")
            guard confirm(MacConfirmation(script: tool, title: title, text: preview.joined(separator: "\n"), remembers: false)) else {
                throw HarnessFailure("The user declined the calendar change.")
            }
            if delete {
                _ = try api.request("DELETE", path: path, approvedConnection: connection)
                return ["deleted": true]
            }
            return try api.request(create ? "POST" : "PATCH", path: path, query: ["fields": fields], body: event, approvedConnection: connection)
        default:
            throw HarnessFailure("Unknown Google Calendar tool.")
        }
    }
}
