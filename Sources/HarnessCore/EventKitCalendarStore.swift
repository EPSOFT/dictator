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
        ["id": id, "summary": MacAppTools.bounded(name, 512), "account": MacAppTools.bounded(account, 512), "primary": isPrimary, "accessRole": writable ? "writer" : "reader"]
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
    var modified: Date?

    var json: [String: Any] {
        var result: [String: Any] = ["summary": MacAppTools.bounded(title, 1024), "calendar_id": calendarID, "start": time.json(time.range.start), "end": time.json(time.range.end), "recurring": recurring]
        result["id"] = id
        result["location"] = location.map { MacAppTools.bounded($0, 1024) }
        result["description"] = notes.map { MacAppTools.bounded($0, 4096) }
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

    var display: String {
        let format = DateIntervalFormatter()
        format.dateStyle = .medium
        format.timeStyle = allDay ? .none : .short
        format.timeZone = allDay ? .current : zone ?? .current
        let last = allDay && range.duration >= 1 ? range.end.addingTimeInterval(-1) : range.end
        let dates = format.string(from: range.start, to: last)
        return allDay ? dates : dates + " (" + format.timeZone.identifier + ")"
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
        } else if start.uppercased().hasSuffix("Z") {
            zone = TimeZone(secondsFromGMT: 0)
        } else {
            let offset = String(start.suffix(6))
            guard let hours = Int(offset.dropFirst().prefix(2)), let minutes = Int(offset.suffix(2)),
                  let fixed = TimeZone(secondsFromGMT: (hours * 60 + minutes) * 60 * (offset.hasPrefix("-") ? -1 : 1)) else {
                throw HarnessFailure("Use start and end timestamps with a time zone. End must be after start.")
            }
            zone = fixed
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
    func save(_ value: MacCalendarEvent, replacing: MacCalendarEvent?, span: EKSpan, schedule: EventKitSchedule) throws -> MacCalendarEvent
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
            let source = calendar.source
            let account = source?.title ?? ""
            let google = source.map { Self.isGoogleCalendar(source: $0.sourceType, account: account, title: calendar.title) } ?? false
            return MacEventCalendar(id: calendar.calendarIdentifier, name: calendar.title, account: account, isPrimary: calendar.calendarIdentifier == primary, writable: calendar.allowsContentModifications, google: google)
        }
    }

    static func isGoogleCalendar(source: EKSourceType, account: String, title: String) -> Bool {
        guard source == .calDAV else { return false }
        let words = account.lowercased().split { !$0.isLetter }
        if words.contains("google") || words.contains("gmail") { return true }
        let address = title.lowercased()
        return address.hasSuffix("@gmail.com") || address.hasSuffix("@googlemail.com") || address.hasSuffix("@group.calendar.google.com")
    }

    private struct EventKey: Codable {
        let identifier: String
        let occurrence: Date?
        let start: Date
    }

    private func snapshot(_ event: EKEvent) throws -> MacCalendarEvent {
        guard let identifier = event.eventIdentifier, let calendarID = event.calendar?.calendarIdentifier,
              let start = event.startDate, let end = event.endDate, end >= start else {
            throw HarnessFailure("Calendar returned an event without a valid identifier or dates.")
        }
        let recurring = event.occurrenceDate != nil || event.hasRecurrenceRules || event.isDetached
        let key = EventKey(identifier: identifier, occurrence: recurring ? event.occurrenceDate ?? start : nil, start: start)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let id = "ek." + (try encoder.encode(key)).base64EncodedString()
        return MacCalendarEvent(id: id, calendarID: calendarID, title: event.title ?? "", time: CalendarEventTime(range: DateInterval(start: start, end: end), allDay: event.isAllDay, zone: event.timeZone), location: event.location, notes: event.notes, recurring: recurring, busy: event.status != .canceled && event.availability != .free && event.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true, modified: event.lastModifiedDate)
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
              let key = try? JSONDecoder().decode(EventKey.self, from: data), !key.identifier.isEmpty,
              (Date.distantPast...Date.distantFuture).contains(key.start) else {
            throw HarnessFailure("An event_id from calendar_list_events is required.")
        }
        if let date = key.occurrence {
            let predicate = store.predicateForEvents(withStart: key.start.addingTimeInterval(-1), end: key.start.addingTimeInterval(1), calendars: [calendar])
            if let match = store.events(matching: predicate).first(where: {
                $0.eventIdentifier == key.identifier && ($0.occurrenceDate ?? $0.startDate) == date
            }) { return match }
        } else if let match = store.event(withIdentifier: key.identifier), match.calendar?.calendarIdentifier == calendar.calendarIdentifier,
                  match.occurrenceDate == nil, !match.hasRecurrenceRules, !match.isDetached {
            return match
        }
        throw HarnessFailure("This event occurrence is no longer available. List events again.")
    }

    func event(_ id: String, calendar calendarID: String) throws -> MacCalendarEvent {
        try queue.sync { try snapshot(occurrence(id, calendar: calendar(calendarID))) }
    }

    private func approvedEvent(_ value: MacCalendarEvent, calendar: EKCalendar) throws -> EKEvent {
        guard let id = value.id else { throw HarnessFailure("An event_id from calendar_list_events is required.") }
        let event = try occurrence(id, calendar: calendar)
        guard event.refresh(), try snapshot(event) == value else { throw HarnessFailure("The event changed. List events and request the change again.") }
        return event
    }

    func save(_ value: MacCalendarEvent, replacing original: MacCalendarEvent?, span: EKSpan, schedule: EventKitSchedule) throws -> MacCalendarEvent {
        try queue.sync { try saveEvent(value, replacing: original, span: span, schedule: schedule) }
    }

    private func saveEvent(_ value: MacCalendarEvent, replacing original: MacCalendarEvent?, span: EKSpan, schedule: EventKitSchedule) throws -> MacCalendarEvent {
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
        schedule.apply(to: event)
        do {
            try store.save(event, span: span)
        } catch {
            store.reset()
            throw error
        }
        if let saved = try? snapshot(event) { return saved }
        var saved = value
        saved.id = nil
        return saved
    }

    func remove(_ value: MacCalendarEvent, span: EKSpan) throws {
        try queue.sync {
            let event = try approvedEvent(value, calendar: calendar(value.calendarID, writable: true))
            try store.remove(event, span: span)
        }
    }
}
