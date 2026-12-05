import Foundation
import XCTest
@testable import HarnessCore

final class UsageLogCalendarTests: XCTestCase {
    func testDigestsUseLocalMidnightsAcrossADaylightSavingChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let formatter = ISO8601DateFormatter()
        func date(_ text: String) throws -> Date {
            return try XCTUnwrap(formatter.date(from: text))
        }
        let now = try date("2025-03-11T07:00:00Z")
        let log = UsageLog(url: nil, journal: Journal(url: nil), calendar: calendar, now: { now })
        log.setEnabled(true)
        XCTAssertEqual(log.record([
            UsageEvent(kind: .chat, name: "Sunday start", date: try date("2025-03-09T08:00:00Z")),
            UsageEvent(kind: .chat, name: "Saturday end", date: try date("2025-03-09T07:59:59Z")),
            UsageEvent(kind: .feature, name: "Monday start", date: try date("2025-03-10T07:00:00Z")),
            UsageEvent(kind: .feature, name: "Sunday end", date: try date("2025-03-10T06:59:59Z")),
            UsageEvent(kind: .chat, name: "Today start", date: now)
        ]), 5)

        let digests = log.digests(after: nil)
        XCTAssertEqual(digests.map(\.day), ["2025-03-08", "2025-03-09", "2025-03-10"])
        let saturday = try XCTUnwrap(digests.first { $0.day == "2025-03-08" }?.digest)
        let sunday = try XCTUnwrap(digests.first { $0.day == "2025-03-09" }?.digest)
        let monday = try XCTUnwrap(digests.first { $0.day == "2025-03-10" }?.digest)
        XCTAssertTrue(saturday.contains("Saturday end at 23:59"))
        XCTAssertTrue(sunday.contains("Sunday start at 00:00"))
        XCTAssertTrue(sunday.contains("Sunday end at 23:59"))
        XCTAssertFalse(sunday.contains("Monday start"))
        XCTAssertTrue(monday.contains("Monday start at 00:00"))
        XCTAssertFalse(monday.contains("Today start"))
        XCTAssertEqual(log.recentSummary(days: 1), monday)
        XCTAssertEqual(log.digests(after: "2025-03-09").map(\.day), ["2025-03-10"])
    }

    func testDaysAreGregorianWhateverCalendarTheMacUses() throws {
        let formatter = ISO8601DateFormatter()
        let opened = try XCTUnwrap(formatter.date(from: "2026-10-28T18:30:00Z"))
        let now = try XCTUnwrap(formatter.date(from: "2026-10-30T12:00:00Z"))
        for identifier in [Calendar.Identifier.buddhist, .persian, .japanese, .republicOfChina, .islamicUmmAlQura, .hebrew] {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Bangkok"))
            let log = UsageLog(url: nil, journal: Journal(url: nil), calendar: calendar, now: { now })
            log.setEnabled(true)
            XCTAssertEqual(log.record([UsageEvent(kind: .chat, name: "Work", date: opened)]), 1)
            let digests = log.digests(after: nil)
            XCTAssertEqual(digests.map(\.day), ["2026-10-29"], "\(identifier): Deep Memory reads the day as a Gregorian date")
            XCTAssertEqual(digests.first?.digest.hasPrefix("On Thursday 2026-10-29 the user used Telegram between 01:30 and 01:30."), true, "\(identifier): the calendar's time zone still sets the day and the time")
            XCTAssertEqual(log.digests(after: "2026-10-28").map(\.day), ["2026-10-29"])
            XCTAssertEqual(log.digests(after: "2026-10-29").map(\.day), [])
            XCTAssertEqual(log.digests(after: "2569-10-28").map(\.day), ["2026-10-29"], "\(identifier): a day an earlier version wrote in the Buddhist calendar doesn't hold back every later day")
        }
    }

    func testDigestsGroupPreviouslyStoredEventsInUnsortedDayOrder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("usage.json")
        let formatter = ISO8601DateFormatter()
        let today = try XCTUnwrap(formatter.date(from: "2025-04-04T00:00:00Z"))
        try Data("""
        {"enabled":true,"events":[
          {"kind":"chat","name":"First","date":"2025-04-02T09:00:00Z"},
          {"kind":"chat","name":"Earlier day","date":"2025-04-01T10:00:00Z"},
          {"kind":"feature","name":"Last","date":"2025-04-02T11:00:00Z"}
        ]}
        """.utf8).write(to: url)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let log = UsageLog(url: url, journal: Journal(url: nil), calendar: calendar, now: { today })
        let digests = log.digests(after: nil)
        XCTAssertEqual(digests.map(\.day), ["2025-04-01", "2025-04-02"])
        let later = try XCTUnwrap(digests.last?.digest)
        XCTAssertTrue(later.contains("First at 09:00"))
        XCTAssertTrue(later.contains("Last at 11:00"))
        XCTAssertFalse(later.contains("Earlier day"))
    }
}
