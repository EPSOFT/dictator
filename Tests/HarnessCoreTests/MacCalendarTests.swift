import EventKit
import XCTest
@testable import HarnessCore

final class MacCalendarTests: XCTestCase {
    private final class Store: MacCalendarStore {
        var access: EKAuthorizationStatus = .fullAccess
        var requestedAccess: EKAuthorizationStatus = .fullAccess
        var requests = 0
        var calendarReads = 0
        var calendarsOnMac = [
            MacEventCalendar(id: "work", name: "Work", account: "Exchange", isPrimary: true, writable: true, google: false),
            MacEventCalendar(id: "home", name: "Home", account: "iCloud", isPrimary: false, writable: false, google: false)
        ]
        var records: [MacCalendarEvent] = []
        var writes: [EKSpan] = []
        var schedules: [EventKitSchedule] = []

        func requestFullAccess(_ completion: @escaping (Error?) -> Void) {
            requests += 1
            access = requestedAccess
            completion(nil)
        }

        func calendars() -> [MacEventCalendar] {
            calendarReads += 1
            return calendarsOnMac
        }

        func events(in range: DateInterval, calendars: [String]) throws -> [MacCalendarEvent] {
            records.filter { calendars.contains($0.calendarID) && $0.time.range.end > range.start && $0.time.range.start < range.end }
        }

        func event(_ id: String, calendar: String) throws -> MacCalendarEvent {
            guard let match = records.first(where: { $0.id == id && $0.calendarID == calendar }) else { throw HarnessFailure("Unknown occurrence.") }
            return match
        }

        func save(_ value: MacCalendarEvent, replacing: MacCalendarEvent?, span: EKSpan, schedule: EventKitSchedule) throws -> MacCalendarEvent {
            schedules.append(schedule)
            var value = value
            value.id = replacing?.id ?? UUID().uuidString
            records.removeAll { $0.id == value.id }
            records.append(value)
            writes.append(span)
            return value
        }

        func remove(_ value: MacCalendarEvent, span: EKSpan) throws {
            records.removeAll { $0.id == value.id }
            writes.append(span)
        }
    }

    private let store = Store()
    private let journal = Journal(url: nil)
    private var approve = true
    private var onConfirm: (() -> Void)?
    private var prompts: [MacConfirmation] = []
    private lazy var integrations = Integrations(url: nil, journal: journal, macCalendarAuthorized: { [store] in store.access == .fullAccess })
    private lazy var native = MacCalendarTools(store: store, enabledAt: { [integrations] in integrations.macCalendarConnection }, confirm: { [weak self] prompt in
        guard let self else { return false }
        self.prompts.append(prompt)
        self.onConfirm?()
        return self.approve
    })
    private lazy var proxy: ProxyServer = {
        let proxy = ProxyServer(config: .default, llmKey: nil, agentAPIKey: "test", journal: journal, usageURL: nil, integrations: integrations)
        proxy.macCalendar = native
        proxy.macMCP = MacMCPServers(url: nil, journal: journal)
        return proxy
    }()

    override func setUp() {
        super.setUp()
        integrations.setMacCalendarEnabled(true)
    }

    private func post(_ path: String, _ object: [String: Any]) throws -> [String: Any] {
        let body = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        let response = exchange("POST /harness/\(path) HTTP/1.1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)", serve: proxy.serve)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any])
    }

    private func call(_ name: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
        try post("macmcp/call_mac_tool", ["server": GoogleCalendarTools.serverID, "tool": name, "arguments": arguments])
    }

    private func result(_ name: String, _ arguments: [String: Any] = [:], file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let reply = try call(name, arguments)
        return try XCTUnwrap(reply["result"] as? [String: Any], "\(reply)", file: file, line: line)
    }

    private func record(_ id: String, _ calendar: String, _ start: String, _ end: String, busy: Bool = true) throws -> MacCalendarEvent {
        MacCalendarEvent(id: id, calendarID: calendar, title: id, time: try CalendarEventTime.parse(ToolArguments(["start": start, "end": end])), busy: busy)
    }

    func testCalendarCatalogAndAccessRolesThroughTheGuestHTTPRoute() throws {
        let inventory = try post("macmcp/list_mac_tools", [:])["result"] as? [String: Any]
        let servers = try XCTUnwrap(inventory?["servers"] as? [[String: Any]])
        let server = try XCTUnwrap(servers.first { $0["id"] as? String == GoogleCalendarTools.serverID })
        XCTAssertEqual(server["name"] as? String, "Calendar")
        let tools = try XCTUnwrap(server["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, ToolCatalog.calendarTools.compactMap { $0["name"] as? String })
        for (native, google) in zip(tools, ToolCatalog.calendarTools) {
            let name = try XCTUnwrap(native["name"] as? String)
            let read = ["calendar_list_calendars", "calendar_list_events", "calendar_find_free_time"].contains(name)
            XCTAssertEqual(native["annotations"] as? [String: Bool], ["readOnlyHint": read, "destructiveHint": name == "calendar_delete_event"])
            XCTAssertEqual(native["inputSchema"] as? NSDictionary, google["inputSchema"] as? NSDictionary)
        }
        XCTAssertEqual(tools.filter { $0["rule"] as? String == "confirm" }.count, 3)
        let calendars = try XCTUnwrap(result("calendar_list_calendars")["items"] as? [[String: Any]])
        XCTAssertEqual(calendars.compactMap { $0["accessRole"] as? String }, ["reader", "writer"])
        XCTAssertEqual(calendars.compactMap { $0["primary"] as? Bool }, [false, true])
        XCTAssertEqual(native.status, .connected(count: 2, accounts: ["Exchange", "iCloud"], hasGoogle: false))
        XCTAssertTrue(native.status.detail.contains(CoreL10n.tr("calendar.mac.googleHint")))
        store.calendarsOnMac.append(MacEventCalendar(id: "g", name: "Another", account: "Google", isPrimary: false, writable: true, google: true))
        XCTAssertFalse(native.status.detail.contains(CoreL10n.tr("calendar.mac.googleHint")))
        XCTAssertTrue(prompts.isEmpty)
    }

    func testGoogleHintUsesTheCalDAVAccountNameOrGoogleCalendarAddress() {
        XCTAssertTrue(EventKitCalendarStore.isGoogleCalendar(source: .calDAV, account: "Work — Google", title: "Meetings"))
        XCTAssertTrue(EventKitCalendarStore.isGoogleCalendar(source: .calDAV, account: "Personal", title: "home@gmail.com"))
        XCTAssertFalse(EventKitCalendarStore.isGoogleCalendar(source: .exchange, account: "Google", title: "Meetings"))
        XCTAssertFalse(EventKitCalendarStore.isGoogleCalendar(source: .calDAV, account: "iCloud", title: "Google Conference"))
    }

    func testConnectionAndPreferredBackendSurviveRestartButPermissionIsCheckedAgain() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        func load() -> Integrations {
            Integrations(url: path, journal: journal, macCalendarAuthorized: { self.store.access == .fullAccess })
        }
        let settings = load()
        settings.markInstalled("maccalendar", true)
        XCTAssertNil(settings.installedAt("maccalendar"))
        settings.setMacCalendarEnabled(true)
        settings.preferGoogleCalendar = true
        let restored = load()
        XCTAssertTrue(restored.preferGoogleCalendar)
        XCTAssertNotNil(restored.installedAt("maccalendar"))
        store.access = .writeOnly
        XCTAssertNil(restored.installedAt("maccalendar"))
        restored.setMacCalendarEnabled(false)
        store.access = .fullAccess
        XCTAssertNil(load().installedAt("maccalendar"))
    }

    func testDeniedWriteOnlyAndRestrictedNeverReadOrWriteAndOfferSettings() throws {
        let states: [(EKAuthorizationStatus, MacCalendarStatus)] = [(.denied, .denied), (.writeOnly, .writeOnly), (.restricted, .restricted)]
        for (access, status) in states {
            store.access = .notDetermined
            store.requestedAccess = access
            native.requestAccess { XCTAssertNil($0) }
            XCTAssertEqual(native.status, status)
            XCTAssertTrue(status.needsSettings)
            XCTAssertNil(native.catalogEntry)
            XCTAssertNil(integrations.installedAt("maccalendar"))
            for tool in ["calendar_list_calendars", "calendar_create_event"] {
                let reply = try call(tool)
                XCTAssertEqual(reply["ok"] as? Bool, false)
                XCTAssertTrue((reply["error"] as? String)?.contains(status.detail) == true)
            }
        }
        XCTAssertEqual(store.requests, 3)
        XCTAssertEqual(store.calendarReads, 0)
        XCTAssertTrue(store.writes.isEmpty)
        store.access = .fullAccess
        integrations.setMacCalendarEnabled(false)
        XCTAssertFalse(native.connected)
        XCTAssertNil(native.catalogEntry)
        XCTAssertFalse(try XCTUnwrap(call("calendar_list_calendars")["ok"] as? Bool))
    }

    func testTodayEventsKeepsItsMacScriptPermissionAndUsesEventKitOnEveryCalendar() throws {
        let day = try XCTUnwrap(Calendar.current.dateInterval(of: .day, for: Date()))
        let time = CalendarEventTime(range: day, allDay: true, zone: nil)
        store.records = ["work", "home"].map { MacCalendarEvent(id: $0, calendarID: $0, title: $0, time: time) }
        var permissions = MacPermissions()
        var allow = false
        let broker = MacScriptBroker(permissions: { permissions }, executor: RecordingExecutor(), journal: journal, calendar: native) { _ in allow }
        func today() throws -> String {
            try broker.perform(name: "today_events", paramsJSON: Data()).get()
        }
        XCTAssertThrowsError(try today())
        XCTAssertEqual(store.calendarReads, 0)
        allow = true
        let output = try today()
        XCTAssertTrue(output.contains("work"))
        XCTAssertTrue(output.contains("home"))
        permissions.scripts["today_events"] = "deny"
        XCTAssertThrowsError(try today())
        permissions.scripts["today_events"] = "allow"
        integrations.setMacCalendarEnabled(false)
        XCTAssertThrowsError(try today())
    }

    func testPagingVisitsEachEventOnceAndRejectsInvalidRanges() throws {
        store.records = try (0..<51).map { try record("event-\($0)", "work", "2026-12-03T10:00:00Z", "2026-12-03T11:00:00Z") }
        let range = ["start": "2026-12-03T09:00:00Z", "end": "2026-12-03T12:00:00Z"]
        func page(_ arguments: [String: String]) throws -> [String: Any] {
            try XCTUnwrap(native.call("calendar_list_events", ToolArguments(arguments)).body["result"] as? [String: Any])
        }
        let first = try page(range)
        let next = try XCTUnwrap(first["nextPageToken"] as? String)
        let last = try page(range.merging(["page_token": next]) { _, value in value })
        let rows = try XCTUnwrap(first["items"] as? [[String: Any]]) + XCTUnwrap(last["items"] as? [[String: Any]])
        XCTAssertEqual(Set(rows.compactMap { $0["id"] as? String }).count, 51)
        XCTAssertNil(last["nextPageToken"])
        for end in ["2040-12-03T12:00:00Z", "2026-12-03T12:00:00", "2026-12-03T12:00:00+04:99", "2026-12-03T12:00:00Zextra"] {
            XCTAssertEqual(try call("calendar_find_free_time", ["start": range["start"]!, "end": end])["ok"] as? Bool, false)
        }
    }

    func testTimedCreateListAndRescheduleWithNamedTimeZone() throws {
        let times = ["start": "2026-12-03T09:00:00-05:00", "end": "2026-12-03T10:00:00-05:00"]
        let created = try result("calendar_create_event", times.merging(["title": "Design", "location": "Studio", "time_zone": "America/New_York"]) { _, new in new })
        let id = try XCTUnwrap(created["id"] as? String)
        XCTAssertEqual(store.records.first?.time.range.start, GoogleCalendarAPI.instant("2026-12-03T14:00:00Z"))
        XCTAssertEqual((created["start"] as? [String: String])?["timeZone"], "America/New_York")
        let listed = try XCTUnwrap(result("calendar_list_events", times)["items"] as? [[String: Any]])
        XCTAssertEqual(listed.compactMap { $0["id"] as? String }, [id])
        let updated = try result("calendar_update_event", ["event_id": id, "start": "2027-07-07T13:00:00Z", "end": "2027-07-07T14:00:00Z", "location": "", "description": "Agenda"])
        XCTAssertEqual((updated["start"] as? [String: String])?["dateTime"], "2027-07-07T09:00:00.000-04:00")
        XCTAssertEqual(store.records.first?.notes, "Agenda")
        XCTAssertEqual(store.records.first?.title, "Design")
        XCTAssertEqual(store.records.first?.location, "")
        XCTAssertTrue(try XCTUnwrap(result("calendar_delete_event", ["event_id": id])["deleted"] as? Bool))
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(prompts.map(\.script), ["calendar_create_event", "calendar_update_event", "calendar_delete_event"])
        XCTAssertFalse(prompts.contains(where: \.remembers))
        XCTAssertEqual(store.writes, [.thisEvent, .thisEvent, .thisEvent])
    }

    func testAllDayDatesKeepExclusiveEndAndMetadataEditsKeepDates() throws {
        let created = try result("calendar_create_event", ["title": "Conference", "start": "2027-03-13", "end": "2027-03-16"])
        let id = try XCTUnwrap(created["id"] as? String)
        let updated = try result("calendar_update_event", ["event_id": id, "title": "Conference week"])
        XCTAssertEqual(updated["start"] as? [String: String], ["date": "2027-03-13"])
        XCTAssertEqual(updated["end"] as? [String: String], ["date": "2027-03-16"])
        let saved = try XCTUnwrap(store.records.first)
        XCTAssertTrue(saved.time.allDay)
        let utc = ISO8601DateFormatter()
        let range: [String: Any] = ["start": utc.string(from: saved.time.range.start), "end": utc.string(from: saved.time.range.end), "calendar_ids": ["work", "home"]]
        XCTAssertEqual(try result("calendar_find_free_time", range)["free"] as? [[String: String]], [])
        XCTAssertEqual(try call("calendar_update_event", ["event_id": id, "start": "2027-02-30", "end": "2027-03-16"])["ok"] as? Bool, false)
        XCTAssertEqual(try call("calendar_update_event", ["event_id": id, "start": "2027-03-13", "end": "2027-03-13T10:00:00Z"])["ok"] as? Bool, false)
        XCTAssertEqual(prompts.count, 2)
    }

    func testRecurringEditsTargetListedOccurrenceAndRequireAnExplicitFutureSpan() throws {
        for day in [3, 4, 5] {
            var event = try record("meeting-\(day)", "work", "2026-12-0\(day)T09:00:00Z", "2026-12-0\(day)T10:00:00Z")
            event.recurring = true
            store.records.append(event)
        }
        let listed = try XCTUnwrap(result("calendar_list_events", ["start": "2026-12-04T00:00:00Z", "end": "2026-12-05T00:00:00Z"])["items"] as? [[String: Any]])
        let id = try XCTUnwrap(listed.first?["id"] as? String)
        XCTAssertEqual(id, "meeting-4")
        _ = try result("calendar_update_event", ["event_id": id, "title": "Changed"])
        _ = try result("calendar_update_event", ["event_id": id, "title": "Changed again", "span": "futureEvents"])
        XCTAssertEqual(try call("calendar_delete_event", ["event_id": id, "span": "series"])["ok"] as? Bool, false)
        _ = try result("calendar_delete_event", ["event_id": id, "span": "thisEvent"])
        _ = try result("calendar_delete_event", ["event_id": "meeting-5", "span": "futureEvents"])
        XCTAssertEqual(store.writes, [.thisEvent, .futureEvents, .thisEvent, .futureEvents])
        XCTAssertEqual(store.records.map(\.title), ["meeting-3"])
        XCTAssertTrue(prompts[0].text.contains(CoreL10n.tr("calendar.mac.thisEvent")))
        XCTAssertTrue(prompts[1].text.contains(CoreL10n.tr("calendar.mac.futureEvents")))
    }

    func testReadOnlyDeclinedWritesAndAccessRevokedDuringConfirmation() throws {
        let fields = ["start": "2026-12-03", "end": "2026-12-04", "title": "Review"]
        store.records = [try record("test", "work", fields["start"]!, fields["end"]!)]
        for tool in ["calendar_create_event", "calendar_update_event", "calendar_delete_event"] {
            let input = fields.merging(["event_id": "test", "calendar_id": "home"]) { _, new in new }
            XCTAssertTrue(try XCTUnwrap(call(tool, input)["error"] as? String).contains("read-only"))
        }
        XCTAssertTrue(prompts.isEmpty)
        approve = false
        for tool in ["calendar_create_event", "calendar_update_event", "calendar_delete_event"] {
            XCTAssertTrue(try XCTUnwrap(call(tool, fields.merging(["event_id": "test"]) { _, new in new })["error"] as? String).contains("declined"))
        }
        approve = true
        onConfirm = { [integrations] in integrations.setMacCalendarEnabled(false) }
        XCTAssertTrue(try XCTUnwrap(call("calendar_create_event", fields)["error"] as? String).contains("access changed"))
        XCTAssertTrue(store.writes.isEmpty)
    }

    func testFreeTimeAcrossCalendarsMergesOverlapsClipsEndpointsAndSkipsFreeEvents() throws {
        store.records = [
            try record("early", "work", "2026-12-03T06:00:00Z", "2026-12-03T09:15:00Z"),
            try record("overlap", "home", "2026-12-03T09:00:00Z", "2026-12-03T10:00:00Z"),
            try record("transparent", "work", "2026-12-03T10:00:00Z", "2026-12-03T10:45:00Z", busy: false),
            try record("late", "home", "2026-12-03T11:00:00Z", "2026-12-03T15:00:00Z")
        ]
        let fields: [String: Any] = ["start": "2026-12-03T08:00:00Z", "end": "2026-12-03T12:00:00Z", "calendar_ids": ["work", "home"]]
        XCTAssertEqual(try result("calendar_find_free_time", fields)["free"] as? [[String: String]], [["start": "2026-12-03T10:00:00.000Z", "end": "2026-12-03T11:00:00.000Z"]])
        let unavailable = fields.merging(["calendar_ids": ["unknown", "work"]]) { _, new in new }
        XCTAssertEqual(try call("calendar_find_free_time", unavailable)["ok"] as? Bool, false)
        XCTAssertTrue(prompts.isEmpty)
    }

    func testSearchAcrossAllCalendarsAndBoundedDescriptions() throws {
        var first = try record("a", "work", "2027-03-14", "2027-03-15")
        first.notes = String(repeating: "x", count: 10000) + " Workshop"
        var second = try record("b", "home", "2027-03-14", "2027-03-15")
        second.location = "Workshop"
        store.records = [first, second, try record("c", "home", "2027-03-14", "2027-03-15")]
        let query: [String: Any] = ["start": "2027-03-13T00:00:00Z", "end": "2027-03-16T00:00:00Z", "text": "workshop"]
        let rows = try XCTUnwrap(result("calendar_list_events", query)["items"] as? [[String: Any]])
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, ["a", "b"])
        XCTAssertEqual((rows[0]["description"] as? String)?.utf8.count, 4096)
        let single = try result("calendar_list_events", query.merging(["calendar_id": "home"]) { _, new in new })
        XCTAssertEqual((single["items"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(try call("calendar_list_events", query.merging(["text": 5]) { _, new in new })["ok"] as? Bool, false)
        XCTAssertTrue(prompts.isEmpty)
    }

    func testScheduleOnlyChangesArePreviewedValidatedAndCanBeCleared() throws {
        let fields: [String: Any] = ["title": "Meeting", "start": "2027-03-14", "end": "2027-03-15", "alarms": [["minutes_before": 15]], "recurrence": ["frequency": "monthly", "interval": 2, "count": 4]]
        let id = try XCTUnwrap(result("calendar_create_event", fields)["id"] as? String)
        XCTAssertEqual(store.schedules.first?.alarms, [.minutesBefore(15)])
        XCTAssertEqual(store.schedules.first?.recurrence?.first?.frequency, .monthly)
        XCTAssertTrue(prompts[0].text.contains("monthly"))
        XCTAssertEqual(try call("calendar_update_event", ["event_id": id, "recurrence": ["frequency": "yearly", "until": "bad"]])["ok"] as? Bool, false)
        _ = try result("calendar_update_event", ["event_id": id, "alarms": [], "recurrence": ["frequency": "none"]])
        XCTAssertEqual(store.schedules.last?.recurrence, [])
        XCTAssertEqual(store.schedules.last?.alarms, [])
        XCTAssertEqual(prompts.count, 2)
    }

    func testDefaultBackendPreferenceAndFallbackUseTheSameServer() throws {
        let credentials = #"{"refreshToken":"r","accessToken":"a","expiresAt":2000000000,"connectedAt":1700000000,"scopes":[]}"#
        let account = GoogleAccount(service: "googlecalendar", title: "Google Calendar", scopes: [], client: { GoogleOAuthClient(clientId: "x", clientSecret: "y") }, read: { credentials }, write: { _ in })
        let api = GoogleCalendarAPI(account: account, fetch: { _ in (200, Data(#"{"items":[{"id":"google-work"}]}"#.utf8)) })
        proxy.calendarTools = GoogleCalendarTools(api: api, signIn: { .success(()) }, confirm: { _ in false })
        func ids() throws -> [String] {
            try XCTUnwrap(result("calendar_list_calendars")["items"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        }
        XCTAssertEqual(try ids(), ["home", "work"])
        integrations.preferGoogleCalendar = true
        XCTAssertEqual(try ids(), ["google-work"])
        integrations.preferGoogleCalendar = false
        store.access = .denied
        XCTAssertEqual(try ids(), ["google-work"])
        proxy.calendarTools = nil
        XCTAssertEqual(try call("calendar_list_calendars")["ok"] as? Bool, false)
    }
}
