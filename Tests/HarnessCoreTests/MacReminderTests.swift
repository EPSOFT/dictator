import Foundation
import XCTest
@testable import HarnessCore

final class MacReminderTests: XCTestCase {
    private final class Store: MacReminderStore {
        var access = MacAppAccess.granted
        var records: [MacReminder] = []
        var schedule: EventKitSchedule?
        func requestAccess(_ completion: @escaping (Error?) -> Void) { access = .granted; completion(nil) }
        func lists() -> [ReminderList] {
            ["home", "work", "shared"].map { ReminderList(id: $0, name: $0, writable: $0 != "shared", primary: $0 == "home") }
        }
        func reminders(in list: String?) -> [MacReminder] { records.filter { list == nil || $0.list == list } }
        func reminder(_ id: String) throws -> MacReminder { try XCTUnwrap(records.first { $0.id == id }) }
        func save(_ value: MacReminder, replacing original: MacReminder?, schedule: EventKitSchedule) -> MacReminder {
            var saved = value
            saved.id = original?.id ?? UUID().uuidString
            self.schedule = schedule
            records.removeAll { $0.id == saved.id }
            records.append(saved)
            return saved
        }
        func delete(_ original: MacReminder) { records.removeAll { $0.id == original.id } }
    }

    private let store = Store()
    private lazy var fixture = MacAppFixture(MacReminderTools(store: store))

    func testSchemasReadsAndBoundedSearch() throws {
        try fixture.verifyCatalog(reads: ["reminders_list_lists", "reminders_list"], writes: ["reminders_create", "reminders_update"], deletes: ["reminders_delete"])
        let due = try MacReminder.date("2027-03-15")
        store.records = (0..<26).map { MacReminder(id: String($0), list: "work", title: "Call", notes: String(repeating: "a", count: 5000), due: due, completed: true) }
        store.records += [MacReminder(id: "other", list: "home", title: "Call"), MacReminder(id: "later", list: "work", title: "Call", due: try MacReminder.date("2027-04-01"), completed: true)]
        let filter: [String: Any] = ["list_id": "work", "completed": true, "text": "call", "due_from": "2027-03-01", "due_before": "2027-04-01"]
        let page = try fixture.result("reminders_list", filter)
        let rows = try XCTUnwrap(page["items"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 25)
        XCTAssertEqual(rows.first?["due"] as? String, "2027-03-15")
        XCTAssertEqual((rows.first?["notes"] as? String)?.utf8.count, 2048)
        let next = try fixture.result("reminders_list", filter.merging(["page_token": try XCTUnwrap(page["nextPageToken"])]) { _, new in new })
        XCTAssertEqual((next["items"] as? [Any])?.count, 1)
        XCTAssertEqual((try fixture.result("reminders_list_lists")["items"] as? [Any])?.count, 3)
        XCTAssertTrue(fixture.prompts.isEmpty)
    }

    func testWritePreviewCompletionMoveAndDeletion() throws {
        let fields: [String: Any] = ["title": "Review", "notes": "Budget", "due": "2027-03-14T09:00:00Z", "priority": 5, "alarms": [["minutes_before": 10]], "recurrence": ["frequency": "weekly", "count": 3]]
        let id = try XCTUnwrap(fixture.result("reminders_create", fields)["reminder_id"] as? String)
        XCTAssertEqual(store.schedule?.alarms, [.minutesBefore(10)])
        XCTAssertEqual(store.schedule?.recurrence?.first?.count, 3)
        XCTAssertTrue(fixture.prompts[0].text.contains("weekly"))
        let edited = try fixture.result("reminders_update", ["reminder_id": id, "list_id": "work", "completed": true])
        XCTAssertEqual(edited["list_id"] as? String, "work")
        XCTAssertEqual(edited["completed"] as? Bool, true)
        XCTAssertNil(store.schedule?.recurrence)
        _ = try fixture.result("reminders_update", ["reminder_id": id, "completed": false])
        _ = try fixture.result("reminders_delete", ["reminder_id": id])
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(fixture.prompts.count, 4)
        XCTAssertTrue(fixture.prompts.allSatisfy { !$0.remembers })
    }

    func testInvalidInputAndRevocationCannotWrite() throws {
        for invalid: [String: Any] in [["priority": true], ["priority": 10], ["due": "2027-02-30"], ["recurrence": ["frequency": "weekly", "interval": 0]], ["alarms": [["at": "bad"]]], ["list_id": "shared"], ["unexpected": 1]] {
            XCTAssertEqual(try fixture.call("reminders_create", invalid.merging(["title": "Test"]) { _, new in new })["ok"] as? Bool, false)
        }
        XCTAssertTrue(fixture.prompts.isEmpty)
        fixture.approve = false
        XCTAssertEqual(try fixture.call("reminders_create", ["title": "Test"])["ok"] as? Bool, false)
        fixture.approve = true
        fixture.duringApproval = { self.fixture.integrations.setMacAppEnabled(.reminders, false) }
        XCTAssertEqual(try fixture.call("reminders_create", ["title": "Test"])["ok"] as? Bool, false)
        XCTAssertTrue(try fixture.catalog().isEmpty)
        fixture.integrations.setMacAppEnabled(.reminders, true)
        store.access = .denied
        XCTAssertNil(fixture.integrations.installedAt("macreminders"))
        XCTAssertEqual(try fixture.call("reminders_list")["ok"] as? Bool, false)
        XCTAssertTrue(store.records.isEmpty)
    }
}
