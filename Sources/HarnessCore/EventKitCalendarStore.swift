import EventKit
import Foundation

struct MacEventCalendar: Equatable {
    let id: String
    let name: String
    let account: String
    let isPrimary: Bool
    let writable: Bool
    let google: Bool

    var json: [String: Any] {
        ["id": id, "summary": name, "account": account, "primary": isPrimary, "accessRole": writable ? "writer" : "reader"]
    }
}

struct MacCalendarEvent: Equatable {
    var id: String?
    let calendarID: String
    var title: String
    var time: CalendarEventTime
    var location: String?
    var notes: String?
    var recurring = false
    var busy = true

    var json: [String: Any] {
        var result: [String: Any] = ["summary": title, "calendar_id": calendarID, "start": time.json(time.range.start), "end": time.json(time.range.end), "recurring": recurring]
        result["id"] = id
        result["location"] = location
        result["description"] = notes
        return result
    }
}

struct CalendarEventTime: Equatable {
    let range: DateInterval
    let allDay: Bool
    let zone: TimeZone?

    private static func dayFormatter(_ zone: TimeZone) -> DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd"
        return format
    }

    func json(_ date: Date) -> [String: String] {
        if allDay { return ["date": Self.dayFormatter(.current).string(from: date)] }
        let format = ISO8601DateFormatter()
        format.timeZone = zone ?? .current
        format.formatOptions.insert(.withFractionalSeconds)
        var value = ["dateTime": format.string(from: date)]
        value["timeZone"] = zone?.identifier
        return value
    }

    static func parse(_ arguments: ToolArguments, existing: CalendarEventTime? = nil) throws -> CalendarEventTime {
        let start = arguments.trimmed("start")
        let end = arguments.trimmed("end")
        if start.count == 10 || end.count == 10 {
            let format = dayFormatter(.current)
            guard let first = format.date(from: start), format.string(from: first) == start,
                  let last = format.date(from: end), format.string(from: last) == end, last > first else {
                throw HarnessFailure("For an all-day event, use two YYYY-MM-DD dates. End is the first day after the event.")
            }
            return CalendarEventTime(range: DateInterval(start: first, end: last), allDay: true, zone: nil)
        }
        let range = try GoogleCalendarAPI.range(arguments)
        let zone: TimeZone?
        if let name = arguments.optionalString("time_zone") {
            guard let named = TimeZone(identifier: name) else { throw HarnessFailure("Use an IANA time_zone such as Europe/London.") }
            zone = named
        } else if let existing, !existing.allDay {
            zone = existing.zone
        } else if start.hasSuffix("Z") {
            zone = TimeZone(secondsFromGMT: 0)
        } else {
            let offset = String(start.suffix(6))
            guard offset.range(of: #"^[+-]\d{2}:\d{2}$"#, options: .regularExpression) != nil,
                  let hours = Int(offset.dropFirst().prefix(2)), let minutes = Int(offset.suffix(2)),
                  let fixed = TimeZone(secondsFromGMT: (hours * 60 + minutes) * 60 * (offset.hasPrefix("-") ? -1 : 1)) else {
                throw HarnessFailure("Use an RFC 3339 start with a time zone.")
            }
            zone = TimeZone.current.secondsFromGMT(for: range.start) == fixed.secondsFromGMT() ? .current : fixed
        }
        return CalendarEventTime(range: range, allDay: false, zone: zone)
    }
}

protocol MacCalendarStore {
    var access: EKAuthorizationStatus { get }
    func requestFullAccess(_ completion: @escaping (Error?) -> Void)
    func calendars() -> [MacEventCalendar]
    func events(in range: DateInterval, calendars: [String]) throws -> [MacCalendarEvent]
    func event(_ id: String, calendar: String) throws -> MacCalendarEvent
    func save(_ value: MacCalendarEvent, replacing: MacCalendarEvent?, span: EKSpan) throws -> MacCalendarEvent
    func remove(_ value: MacCalendarEvent, span: EKSpan) throws
}

final class EventKitCalendarStore: MacCalendarStore {
    private let queue = DispatchQueue(label: "Dictator.EventKit", qos: .userInitiated)
    private lazy var store = EKEventStore()

    var access: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    func requestFullAccess(_ completion: @escaping (Error?) -> Void) {
        queue.async {
            self.store.requestFullAccessToEvents { _, error in completion(error) }
        }
    }

    func calendars() -> [MacEventCalendar] {
        queue.sync { visibleCalendars() }
    }

    private func visibleCalendars() -> [MacEventCalendar] {
        let primary = store.defaultCalendarForNewEvents?.calendarIdentifier
        return store.calendars(for: .event).map { calendar in
            let account = calendar.source.title
            let google = calendar.source.sourceType == .calDAV && [account, calendar.title].contains { name in
                let lower = name.lowercased()
                return lower == "gmail" || lower.contains("google") || lower.contains("gmail.com") || lower.contains("googlemail.com")
            }
            return MacEventCalendar(id: calendar.calendarIdentifier, name: calendar.title, account: account, isPrimary: calendar.calendarIdentifier == primary, writable: calendar.allowsContentModifications, google: google)
        }
    }

    private struct EventKey: Codable {
        let identifier: String
        let occurrence: Date?
        let start: Date
    }

    private func snapshot(_ event: EKEvent) throws -> MacCalendarEvent {
        guard let identifier = event.eventIdentifier, let start = event.startDate, let end = event.endDate, end >= start else {
            throw HarnessFailure("Calendar returned an event without a valid identifier or dates.")
        }
        let recurring = event.hasRecurrenceRules || event.isDetached
        let key = EventKey(identifier: identifier, occurrence: recurring ? event.occurrenceDate ?? start : nil, start: start)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let id = "ek." + (try encoder.encode(key)).base64EncodedString()
        return MacCalendarEvent(id: id, calendarID: event.calendar.calendarIdentifier, title: event.title ?? "", time: CalendarEventTime(range: DateInterval(start: start, end: end), allDay: event.isAllDay, zone: event.timeZone), location: event.location, notes: event.notes, recurring: recurring, busy: event.status != .canceled && event.availability != .free && event.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true)
    }

    private func calendar(_ id: String, writable: Bool = false) throws -> EKCalendar {
        guard let calendar = store.calendar(withIdentifier: id), calendar.allowedEntityTypes.contains(.event) else {
            throw HarnessFailure("This calendar is no longer available. List calendars again.")
        }
        guard !writable || calendar.allowsContentModifications else { throw HarnessFailure("This calendar is read-only.") }
        return calendar
    }

    func events(in range: DateInterval, calendars ids: [String]) throws -> [MacCalendarEvent] {
        try queue.sync {
            let calendars = try ids.map { try calendar($0) }
            let predicate = store.predicateForEvents(withStart: range.start, end: range.end, calendars: calendars)
            return try store.events(matching: predicate).map(snapshot)
        }
    }

    private func occurrence(_ id: String, calendar: EKCalendar) throws -> EKEvent {
        guard id.hasPrefix("ek."), id.utf8.count < 8192, let data = Data(base64Encoded: String(id.dropFirst(3))),
              let key = try? JSONDecoder().decode(EventKey.self, from: data) else {
            throw HarnessFailure("Use an event_id from calendar_list_events.")
        }
        if let date = key.occurrence {
            let predicate = store.predicateForEvents(withStart: key.start.addingTimeInterval(-1), end: key.start.addingTimeInterval(1), calendars: [calendar])
            if let match = store.events(matching: predicate).first(where: {
                $0.eventIdentifier == key.identifier && ($0.occurrenceDate ?? $0.startDate) == date
            }) { return match }
        } else if let match = store.event(withIdentifier: key.identifier), match.calendar.calendarIdentifier == calendar.calendarIdentifier,
                  !match.hasRecurrenceRules, !match.isDetached {
            return match
        }
        throw HarnessFailure("This event occurrence is no longer available. List events again.")
    }

    func event(_ id: String, calendar idOfCalendar: String) throws -> MacCalendarEvent {
        try queue.sync { try snapshot(occurrence(id, calendar: calendar(idOfCalendar))) }
    }

    private func approvedEvent(_ value: MacCalendarEvent, calendar: EKCalendar) throws -> EKEvent {
        guard let id = value.id else { throw HarnessFailure("Missing event identifier.") }
        let event = try occurrence(id, calendar: calendar)
        guard try snapshot(event) == value else { throw HarnessFailure("The event changed. List events and request the change again.") }
        return event
    }

    func save(_ value: MacCalendarEvent, replacing original: MacCalendarEvent?, span: EKSpan) throws -> MacCalendarEvent {
        try queue.sync { try saveEvent(value, replacing: original, span: span) }
    }

    private func saveEvent(_ value: MacCalendarEvent, replacing original: MacCalendarEvent?, span: EKSpan) throws -> MacCalendarEvent {
        let target = try calendar(value.calendarID, writable: true)
        let event = try original.map { try approvedEvent($0, calendar: target) } ?? EKEvent(eventStore: store)
        if original == nil { event.calendar = target }
        if original?.title != value.title { event.title = value.title }
        if original?.time != value.time {
            event.timeZone = value.time.zone
            event.isAllDay = value.time.allDay
            event.startDate = value.time.range.start
            event.endDate = value.time.range.end
        }
        if original?.location != value.location { event.location = value.location }
        if original?.notes != value.notes { event.notes = value.notes }
        do {
            try store.save(event, span: span)
        } catch {
            store.reset()
            throw error
        }
        return try snapshot(event)
    }

    func remove(_ value: MacCalendarEvent, span: EKSpan) throws {
        try queue.sync {
            let event = try approvedEvent(value, calendar: calendar(value.calendarID, writable: true))
            try store.remove(event, span: span)
        }
    }
}
