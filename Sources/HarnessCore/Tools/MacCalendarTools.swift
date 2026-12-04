import EventKit
import Foundation

public enum MacCalendarStatus: Equatable {
    case disconnected, denied, restricted, writeOnly
    case connected(count: Int, accounts: [String], hasGoogle: Bool)

    fileprivate var permissionMessageKey: String? {
        switch self {
        case .denied: return "diagnostic.macCalendar.denied"
        case .restricted: return "diagnostic.macCalendar.restricted"
        case .writeOnly: return "diagnostic.macCalendar.writeOnly"
        default: return nil
        }
    }

    public var needsSettings: Bool { permissionMessageKey != nil }

    public var connected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var detail: String {
        if let permissionMessageKey { return CoreL10n.tr(permissionMessageKey) }
        if case let .connected(count, accounts, hasGoogle) = self {
            let countText = CoreL10n.tr("calendar.mac.count", CoreL10n.argument(count))
            let summary = ([countText] + accounts).joined(separator: " · ")
            return hasGoogle ? summary : summary + "\n" + CoreL10n.tr("calendar.mac.googleHint")
        }
        return CoreL10n.tr("service.maccalendar.summary")
    }
}

protocol CalendarToolBackend {
    var catalogEntry: [String: Any]? { get }
    func call(_ tool: String, _ arguments: ToolArguments) -> ToolReply
}

public final class MacCalendarTools: CalendarToolBackend {
    private let store: MacCalendarStore
    private let enabledAt: () -> Date?
    private let confirm: (MacConfirmation) -> Bool

    init(store: MacCalendarStore, enabledAt: @escaping () -> Date?, confirm: @escaping (MacConfirmation) -> Bool) {
        self.store = store
        self.enabledAt = enabledAt
        self.confirm = confirm
    }

    public var status: MacCalendarStatus {
        switch store.access {
        case .fullAccess:
            guard enabledAt() != nil else { return .disconnected }
            let calendars = store.calendars()
            return .connected(count: calendars.count, accounts: Set(calendars.map(\.account).filter { !$0.isEmpty }).sorted(), hasGoogle: calendars.contains(where: \.google))
        case .denied: return .denied
        case .writeOnly: return .writeOnly
        case .restricted: return .restricted
        case .notDetermined: return .disconnected
        @unknown default: return .restricted
        }
    }

    var connected: Bool { enabledAt() != nil && store.access == .fullAccess }

    func requestAccess(_ completion: @escaping (Error?) -> Void) {
        if store.access == .fullAccess { completion(nil) } else { store.requestFullAccess(completion) }
    }

    var catalogEntry: [String: Any]? {
        connected ? ToolCatalog.calendarEntry(name: "Calendar", native: true) : nil
    }

    private func connection() throws -> Date {
        guard let connection = enabledAt(), store.access == .fullAccess else {
            if let key = status.permissionMessageKey { throw HarnessFailure(CoreL10n.message(key)) }
            throw HarnessFailure("Open Dictator → Plugins → Calendar → Connect.")
        }
        return connection
    }

    func todayEvents(now: Date = Date()) -> Result<String, MacScriptError> {
        do {
            _ = try connection()
            guard let day = Calendar.current.dateInterval(of: .day, for: now) else { throw HarnessFailure("Invalid calendar date.") }
            let ids = store.calendars().map(\.id)
            guard !ids.isEmpty else { return .success("no events today") }
            let events = try store.events(in: day, calendars: ids).sorted { $0.time.range.start < $1.time.range.start }
            let lines = events.map { DateFormatter.localizedString(from: $0.time.range.start, dateStyle: .none, timeStyle: .short) + "  " + $0.title }
            return .success(lines.isEmpty ? "no events today" : String(lines.joined(separator: "\n").prefix(8000)))
        } catch {
            return .failure(.failed(HarnessFailure(error).message))
        }
    }

    func call(_ tool: String, _ arguments: ToolArguments) -> ToolReply {
        do {
            let connection = try connection()
            let calendars = store.calendars()
            func calendar(_ id: String) throws -> MacEventCalendar {
                guard let match = calendars.first(where: { id == "primary" ? $0.isPrimary : $0.id == id }) else {
                    throw HarnessFailure("Calendar not found. Choose an ID from calendar_list_calendars.")
                }
                return match
            }
            switch tool {
            case "calendar_list_calendars":
                return .ok(try page(calendars.sorted { $0.id < $1.id }, arguments, json: \.json))
            case "calendar_list_events", "calendar_find_free_time":
                let range = try GoogleCalendarAPI.range(arguments)
                guard let limit = Calendar(identifier: .gregorian).date(byAdding: .year, value: 4, to: range.start), range.end <= limit else {
                    throw HarnessFailure("Choose a range of four years or less.")
                }
                if tool == "calendar_find_free_time" {
                    let ids = try GoogleCalendarAPI.calendarIDs(arguments).map { try calendar($0).id }
                    let events = try store.events(in: range, calendars: ids)
                    return .ok(GoogleCalendarAPI.freeIntervals(in: range, busy: events.filter(\.busy).map(\.time.range)))
                }
                let text = arguments.optionalString("text")
                if let query = arguments.object["text"] { try MacToolField.text(512).validate(query, key: "text") }
                let ids: [String]
                if text != nil, arguments["calendar_id"] == nil {
                    ids = calendars.map(\.id)
                } else {
                    ids = [try calendar(arguments.optionalString("calendar_id") ?? "primary").id]
                }
                let matches = ids.isEmpty ? [] : try store.events(in: range, calendars: ids)
                let events = matches.filter { event in
                    guard let text else { return true }
                    return [event.title, event.location, event.notes].compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(text) }
                }.sorted {
                    ($0.time.range.start, $0.id ?? "") < ($1.time.range.start, $1.id ?? "")
                }
                return .ok(try page(events, arguments, json: \.json))
            case "calendar_create_event", "calendar_update_event", "calendar_delete_event":
                let target = try calendar(arguments.optionalString("calendar_id") ?? "primary")
                guard target.writable else { throw HarnessFailure("This calendar is read-only.") }
                return .ok(try write(tool, arguments, target: target, connection: connection))
            default: throw HarnessFailure("Unknown Calendar tool.")
            }
        } catch {
            return .fail(HarnessFailure(error).message)
        }
    }

    private func page<Row>(_ rows: [Row], _ arguments: ToolArguments, json: KeyPath<Row, [String: Any]>) throws -> [String: Any] {
        guard let start = Int(arguments.optionalString("page_token") ?? "0"), (0...rows.count).contains(start) else {
            throw HarnessFailure("Invalid page_token. List again from the first page.")
        }
        let items = rows.dropFirst(start).prefix(50)
        var result: [String: Any] = ["items": items.map { $0[keyPath: json] }]
        if items.endIndex < rows.endIndex { result["nextPageToken"] = String(items.endIndex) }
        return result
    }

    private func write(_ tool: String, _ arguments: ToolArguments, target: MacEventCalendar, connection: Date) throws -> [String: Any] {
        let create = tool == "calendar_create_event"
        let delete = tool == "calendar_delete_event"
        let span: EKSpan
        guard let scope = (arguments["span"] ?? "thisEvent") as? String else { throw HarnessFailure("Use span thisEvent or futureEvents.") }
        switch scope {
        case "thisEvent": span = .thisEvent
        case "futureEvents" where !create: span = .futureEvents
        default: throw HarnessFailure("Use span thisEvent or futureEvents.")
        }
        let original = create ? nil : try store.event(arguments.trimmed("event_id"), calendar: target.id)
        var edited: MacCalendarEvent
        if let original {
            edited = original
        } else {
            edited = MacCalendarEvent(calendarID: target.id, title: "", time: try CalendarEventTime.parse(arguments))
        }
        let schedule = try EventKitSchedule.parse(arguments)
        if !delete {
            if create || arguments["title"] != nil {
                let title = arguments.trimmed("title")
                guard !title.isEmpty else { throw HarnessFailure("The event needs a title.") }
                edited.title = title
            }
            if !create && (arguments["start"] != nil || arguments["end"] != nil) {
                edited.time = try CalendarEventTime.parse(arguments, existing: original?.time)
            }
            if let location = arguments.optionalString("location") { edited.location = location }
            if let notes = arguments.optionalString("description") { edited.notes = notes }
            guard edited != original || schedule != EventKitSchedule() else { throw HarnessFailure("Specify the event fields to change.") }
        }
        let title = CoreL10n.tr(delete ? "calendar.mac.delete" : create ? "calendar.mac.create" : "calendar.mac.update")
        var preview = [target.account, target.name]
        if edited.recurring || span == .futureEvents {
            preview.append(CoreL10n.tr(span == .thisEvent ? "calendar.mac.thisEvent" : "calendar.mac.futureEvents"))
        }
        if let original, original.title != edited.title { preview.append(original.title) }
        preview.append(edited.title)
        if let original, original.time != edited.time { preview.append(original.time.display) }
        preview.append(edited.time.display)
        if let location = edited.location, !location.isEmpty {
            preview.append(location)
        } else if original?.location?.isEmpty == false {
            preview.append(CoreL10n.tr("calendar.mac.removeLocation"))
        }
        if let notes = edited.notes, !notes.isEmpty {
            preview.append(notes)
        } else if original?.notes?.isEmpty == false {
            preview.append(CoreL10n.tr("calendar.mac.removeDescription"))
        }
        if schedule != EventKitSchedule() {
            preview.append(try MacAppTools.preview(arguments.object.filter { EventKitSchedule.fields[$0.key] != nil }))
        }
        guard confirm(MacConfirmation(script: tool, title: title, text: preview.joined(separator: "\n"), remembers: false)) else {
            throw HarnessFailure("The user declined the calendar change.")
        }
        guard enabledAt() == connection, store.access == .fullAccess else { throw HarnessFailure("Calendar access changed. Connect Calendar and try again.") }
        if delete {
            try store.remove(edited, span: span)
            return ["deleted": true]
        }
        return try store.save(edited, replacing: original, span: span, schedule: schedule).json
    }
}
