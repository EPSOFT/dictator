import EventKit
import Foundation

struct ReminderList {
    let id: String
    let name: String
    let writable: Bool
    let primary: Bool

    var json: [String: Any] {
        ["id": id, "name": MacAppTools.bounded(name, 512), "writable": writable, "primary": primary]
    }
}

struct MacReminder: Equatable {
    var id: String?
    var modified: Date?
    var list: String
    var title: String
    var notes = ""
    var due: DateComponents?
    var priority = 0
    var completed = false
    var recurring = false
    var alarmCount = 0

    var json: [String: Any] {
        var result: [String: Any] = ["list_id": list, "title": MacAppTools.bounded(title, 512), "notes": MacAppTools.bounded(notes, 2048), "priority": priority, "completed": completed, "recurring": recurring, "alarm_count": alarmCount]
        result["reminder_id"] = id
        if let due, let date = due.date {
            result["due"] = due.hour == nil ? String(format: "%04d-%02d-%02d", due.year ?? 0, due.month ?? 0, due.day ?? 0) : ISO8601DateFormatter().string(from: date)
        }
        return result
    }

    static func date(_ value: String) throws -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        if let instant = GoogleCalendarAPI.instant(value) {
            calendar.timeZone = .gmt
            return calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: instant)
        }
        let format = DateFormatter()
        format.calendar = calendar
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd"
        guard value.count == 10, let day = format.date(from: value), format.string(from: day) == value else { throw MacToolField.invalid("due") }
        return calendar.dateComponents([.calendar, .year, .month, .day], from: day)
    }
}

protocol MacReminderStore: MacAppPermission {
    func lists() -> [ReminderList]
    func reminders(in list: String?) throws -> [MacReminder]
    func reminder(_ id: String) throws -> MacReminder
    func save(_ value: MacReminder, replacing: MacReminder?, schedule: EventKitSchedule) throws -> MacReminder
    func delete(_ original: MacReminder) throws
}

final class EventKitReminderStore: MacReminderStore {
    private let queue = DispatchQueue(label: "Dictator.Reminders", qos: .userInitiated)
    private lazy var store = EKEventStore()

    var access: MacAppAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return .granted
        case .notDetermined: return .undetermined
        default: return .denied
        }
    }

    func requestAccess(_ completion: @escaping (Error?) -> Void) {
        queue.async { self.store.requestFullAccessToReminders { _, error in completion(error) } }
    }

    func lists() -> [ReminderList] {
        queue.sync {
            let primary = store.defaultCalendarForNewReminders()?.calendarIdentifier
            return store.calendars(for: .reminder).map { ReminderList(id: $0.calendarIdentifier, name: $0.title, writable: $0.allowsContentModifications, primary: $0.calendarIdentifier == primary) }
        }
    }

    private func list(_ id: String) throws -> EKCalendar {
        guard let list = store.calendar(withIdentifier: id), list.allowedEntityTypes.contains(.reminder) else { throw MacToolField.invalid("list_id") }
        return list
    }

    private func item(_ id: String) throws -> EKReminder {
        guard let item = store.calendarItem(withIdentifier: id) as? EKReminder else { throw MacToolField.invalid("reminder_id") }
        return item
    }

    private func snapshot(_ item: EKReminder) -> MacReminder {
        MacReminder(id: item.calendarItemIdentifier, modified: item.lastModifiedDate, list: item.calendar.calendarIdentifier, title: item.title ?? "", notes: item.notes ?? "", due: item.dueDateComponents, priority: item.priority, completed: item.isCompleted, recurring: item.hasRecurrenceRules, alarmCount: item.alarms?.count ?? 0)
    }

    func reminders(in id: String?) throws -> [MacReminder] {
        try queue.sync {
            let lists = try id.map { [try list($0)] }
            let predicate = store.predicateForReminders(in: lists)
            let group = DispatchGroup()
            group.enter()
            var fetched: [EKReminder]?
            let token = store.fetchReminders(matching: predicate) { result in
                fetched = result
                group.leave()
            }
            guard group.wait(timeout: .now() + 30) == .success, let fetched else {
                store.cancelFetchRequest(token)
                throw HarnessFailure(CoreL10n.message("macApp.unavailable"))
            }
            return fetched.map(snapshot)
        }
    }

    func reminder(_ id: String) throws -> MacReminder {
        try queue.sync { snapshot(try item(id)) }
    }

    private func approved(_ original: MacReminder) throws -> EKReminder {
        let item = try item(original.id ?? "")
        guard item.refresh(), item.calendar.allowsContentModifications, snapshot(item) == original else { throw HarnessFailure(CoreL10n.message("macApp.changed")) }
        return item
    }

    func save(_ value: MacReminder, replacing original: MacReminder?, schedule: EventKitSchedule) throws -> MacReminder {
        try queue.sync {
            let target = try list(value.list)
            guard target.allowsContentModifications else { throw MacToolField.invalid("list_id") }
            let reminder = try original.map(approved) ?? EKReminder(eventStore: store)
            if original?.list != value.list { reminder.calendar = target }
            if original?.title != value.title { reminder.title = value.title }
            if original?.notes != value.notes { reminder.notes = value.notes }
            if original?.due != value.due { reminder.dueDateComponents = value.due }
            if original?.priority != value.priority { reminder.priority = value.priority }
            if original?.completed != value.completed { reminder.isCompleted = value.completed }
            schedule.apply(to: reminder)
            do {
                try store.save(reminder, commit: true)
            } catch {
                store.reset()
                throw error
            }
            return snapshot(reminder)
        }
    }

    func delete(_ original: MacReminder) throws {
        try queue.sync { try store.remove(approved(original), commit: true) }
    }
}
