import EventKit
import Foundation

struct EventKitSchedule: Equatable {
    enum Alarm: Equatable {
        case absolute(Date)
        case minutesBefore(Int)

        var alarm: EKAlarm {
            switch self {
            case let .absolute(date): return EKAlarm(absoluteDate: date)
            case let .minutesBefore(minutes): return EKAlarm(relativeOffset: -Double(minutes) * 60)
            }
        }
    }

    struct Recurrence: Equatable {
        let frequency: EKRecurrenceFrequency
        let interval: Int
        let count: Int?
        let until: Date?

        var rule: EKRecurrenceRule {
            let end = count.map(EKRecurrenceEnd.init(occurrenceCount:)) ?? until.map(EKRecurrenceEnd.init(end:))
            return EKRecurrenceRule(recurrenceWith: frequency, interval: interval, end: end)
        }
    }

    var alarms: [Alarm]?
    var recurrence: [Recurrence]?

    var requiresDate: Bool {
        recurrence?.isEmpty == false || alarms?.contains { alarm in
            if case .minutesBefore = alarm { return true }
            return false
        } == true
    }

    static let fields: [String: MacToolField] = [
        "alarms": .array(.object(["at": .text(64), "minutes_before": .integer(0...40320)], required: []), 5),
        "recurrence": .object(["frequency": .choice(["none", "daily", "weekly", "monthly", "yearly"]), "interval": .integer(1...999), "count": .integer(1...9999), "until": .text(64)], required: ["frequency"])
    ]

    static func parse(_ arguments: ToolArguments) throws -> Self {
        var schedule = Self()
        for (name, field) in fields {
            if let value = arguments.object[name] { try field.validate(value, key: name) }
        }
        if let values = arguments["alarms"] as? [[String: Any]] {
            schedule.alarms = try values.map { alarm in
                guard alarm.count == 1 else { throw MacToolField.invalid("alarms") }
                if let minutes = alarm["minutes_before"] as? Int { return .minutesBefore(minutes) }
                guard let at = alarm["at"] as? String, let date = GoogleCalendarAPI.instant(at) else { throw MacToolField.invalid("alarms.at") }
                return .absolute(date)
            }
        }
        if let value = arguments["recurrence"] as? [String: Any] {
            let fields = ToolArguments(value)
            let frequencies: [String: EKRecurrenceFrequency] = ["daily": .daily, "weekly": .weekly, "monthly": .monthly, "yearly": .yearly]
            if fields.string("frequency") == "none", value.count == 1 {
                schedule.recurrence = []
            } else {
                guard let frequency = frequencies[fields.string("frequency")] else { throw MacToolField.invalid("recurrence.frequency") }
                let until = fields.optionalString("until").flatMap(GoogleCalendarAPI.instant)
                let count = fields.int("count")
                guard fields["until"] == nil || (until != nil && count == nil) else { throw MacToolField.invalid("recurrence.until") }
                schedule.recurrence = [Recurrence(frequency: frequency, interval: fields.int("interval") ?? 1, count: count, until: until)]
            }
        }
        return schedule
    }

    func apply(to item: EKCalendarItem) {
        if let alarms { item.alarms = alarms.map(\.alarm) }
        if let recurrence { item.recurrenceRules = recurrence.map(\.rule) }
    }
}
