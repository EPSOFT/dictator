import XCTest
@testable import HarnessCore

final class GoogleCalendarTests: XCTestCase {
    private let start = "2026-12-03T09:00:00+01:00"
    private let end = "2026-12-03T12:00:00+01:00"

    private final class Fixture {
        var stored: String?
        var now = Date()
        var tokenReply: (Int, Data)? = Fixture.json([
            "access_token": "access", "refresh_token": "refresh", "expires_in": 3600,
            "scope": GoogleCalendarAPI.scopes.joined(separator: " ")
        ])
        var apiReply: GoogleAccount.Fetch = { _ in Fixture.json([:]) }
        var exchanges: [[String: String]] = []
        var requests: [URLRequest] = []
        var revoked: [String] = []
        var confirmations: [MacConfirmation] = []
        var approve = true
        var onConfirm: (() -> Void)?

        static func json(_ object: [String: Any], status: Int = 200) -> (Int, Data) {
            (status, try! JSONSerialization.data(withJSONObject: object))
        }

        lazy var account = GoogleAccount(service: "googlecalendar", title: "Google Calendar", scopes: GoogleCalendarAPI.scopes, client: {
            GoogleOAuthClient(clientId: "test-client", clientSecret: "test-secret")
        }, read: { self.stored }, write: { self.stored = $0 }, fetch: { request in
            let fields = ChatGPTLoopback.parse(query: String(decoding: request.httpBody ?? Data(), as: UTF8.self))
            if request.url?.absoluteString == GoogleAccount.revokeURL {
                self.revoked.append(fields["token"] ?? "")
                return (200, Data())
            }
            XCTAssertEqual(request.url?.absoluteString, GoogleAccount.tokenURL)
            self.exchanges.append(fields)
            return self.tokenReply
        }, now: { self.now })

        func connect() -> Result<Void, HarnessFailure> {
            account.beginSignIn(redirectURI: "http://127.0.0.1:23456/callback").flatMap { flow in
                self.account.completeSignIn(flow, callback: ["state": flow.state, "code": "code"]).map { _ in () }
            }
        }

        lazy var calendar = GoogleCalendarTools(api: GoogleCalendarAPI(account: account, fetch: { request in
            self.requests.append(request)
            return self.apiReply(request)
        }), signIn: connect, confirm: { prompt in
            self.confirmations.append(prompt)
            self.onConfirm?()
            return self.approve
        })

        lazy var proxy: ProxyServer = {
            let journal = Journal(url: nil)
            let proxy = ProxyServer(config: .default, llmKey: nil, agentAPIKey: "test", journal: journal, usageURL: nil, integrations: Integrations(url: nil, journal: journal, googleConfigured: { true }, calendarConnectedAt: { self.account.credentials?.connectedAt }))
            proxy.macMCP = MacMCPServers(url: nil, journal: journal)
            proxy.calendarTools = calendar
            return proxy
        }()

        func call(_ service: String, _ tool: String, _ input: [String: Any] = [:]) -> [String: Any] {
            let body = try! JSONSerialization.data(withJSONObject: input)
            return proxy.tools.call(service: service, tool: tool, body: body)?.body ?? [:]
        }

        func eventTool(_ tool: String, _ input: [String: Any] = [:]) -> [String: Any] {
            call("macmcp", "call_mac_tool", ["server": GoogleCalendarTools.serverID, "tool": tool, "arguments": input])
        }

        func catalog() -> [[String: Any]] {
            let result = call("macmcp", "list_mac_tools")["result"] as? [String: Any]
            let servers = result?["servers"] as? [[String: Any]]
            return servers?.first { $0["id"] as? String == GoogleCalendarTools.serverID }?["tools"] as? [[String: Any]] ?? []
        }
    }

    func testSearchUsesGoogleQueryAndUnsupportedFieldsFailBeforeConfirmation() throws {
        let fixture = Fixture()
        try fixture.connect().get()
        let query = ["start": start, "end": end, "text": "Workshop"]
        XCTAssertEqual(fixture.eventTool("calendar_list_events", query)["ok"] as? Bool, false)
        fixture.apiReply = { _ in Fixture.json(["items": [["description": String(repeating: "x", count: 12000)]]]) }
        let page = fixture.eventTool("calendar_list_events", query.merging(["calendar_id": "primary"]) { _, new in new })["result"] as? [String: Any]
        XCTAssertEqual((page?["items"] as? [[String: String]])?.first?["description"]?.utf8.count, 4096)
        let request = try XCTUnwrap(fixture.requests.first?.url)
        XCTAssertTrue(URLComponents(url: request, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "q", value: "Workshop")) == true)
        for tool in ["calendar_create_event", "calendar_update_event"] {
            let reply = fixture.eventTool(tool, ["alarms": [], "recurrence": ["frequency": "none"]])
            XCTAssertTrue((reply["error"] as? String)?.contains("Mac Calendar") == true)
        }
        XCTAssertTrue(fixture.confirmations.isEmpty)
        XCTAssertEqual(fixture.requests.count, 1)
    }

    func testBrowserSignInExchangesTheCodeAndShowsSuccessOnlyAfterSavingTheGrant() throws {
        let f = Fixture()
        let browser = expectation(description: "Google redirect answered")
        let flow = GoogleSignIn(account: f.account) { url in
            let query = ChatGPTLoopback.parse(query: url.query ?? "")
            XCTAssertEqual(url.host, "accounts.google.com")
            XCTAssertEqual(Set((query["scope"] ?? "").components(separatedBy: " ")), Set(GoogleAccount.identityScopes + GoogleCalendarAPI.scopes))
            XCTAssertEqual(query["access_type"], "offline")
            XCTAssertEqual(query["code_challenge_method"], "S256")
            XCTAssertEqual(query["login_hint"], "user@example.org")
            var callback = URLComponents(string: query["redirect_uri"]!)!
            XCTAssertEqual(callback.host, "127.0.0.1")
            callback.queryItems = [URLQueryItem(name: "state", value: query["state"]), URLQueryItem(name: "code", value: "browser-code")]
            URLSession.shared.dataTask(with: callback.url!) { data, _, error in
                XCTAssertNil(error)
                XCTAssertTrue(String(decoding: data ?? Data(), as: UTF8.self).contains("Google Calendar"))
                browser.fulfill()
            }.resume()
        }
        var running: [Bool] = []
        let grant = try flow.run(timeout: 4, loginHint: "user@example.org", stateChanged: { running.append(flow.isRunning) }).get()
        wait(for: [browser], timeout: 5)
        XCTAssertEqual(running, [true, false])
        XCTAssertEqual(grant.refreshToken, "refresh")
        XCTAssertTrue(f.stored?.contains("refresh") == true)
        XCTAssertEqual(f.exchanges.first?["code"], "browser-code")
        XCTAssertEqual(f.exchanges.first?["code_verifier"]?.count, 64)
    }

    func testCancelStateMismatchPartialConsentAndNetworkNeverConnect() throws {
        let f = Fixture()
        var flow: GoogleSignIn!
        flow = GoogleSignIn(account: f.account) { _ in flow.cancel() }
        XCTAssertThrowsError(try flow.run(timeout: 1).get()) { XCTAssertTrue(String(describing: $0).contains("cancelled")) }
        let authorization = try f.account.beginSignIn(redirectURI: "http://127.0.0.1:1/callback").get()
        XCTAssertThrowsError(try f.account.completeSignIn(authorization, callback: ["state": "wrong", "code": "x"]).get())
        let refusal = ["state": authorization.state, "error": "access_denied"]
        XCTAssertThrowsError(try f.account.completeSignIn(authorization, callback: refusal).get()) {
            XCTAssertTrue(String(describing: $0).contains("did not grant access to Google Calendar"))
        }
        XCTAssertTrue(f.exchanges.isEmpty)
        f.tokenReply = Fixture.json(["access_token": "a", "refresh_token": "r", "scope": GoogleCalendarAPI.scopes[0]])
        XCTAssertThrowsError(try f.connect().get()) { XCTAssertTrue(String(describing: $0).contains("every permission")) }
        f.tokenReply = nil
        XCTAssertThrowsError(try f.connect().get()) { XCTAssertTrue(String(describing: $0).contains("internet")) }
        XCTAssertNil(f.stored)
        XCTAssertTrue(f.catalog().isEmpty)
    }

    func testTheExistingPrivateFeedRemainsSelectableAlongsideGoogleSignIn() throws {
        let builtIn = Integrations.builtIn
        let feed = try XCTUnwrap(builtIn.first { $0.id == "calendar" })
        XCTAssertEqual(feed.secrets.map(\.name), ["CALENDAR_ICS_URL"])
        XCTAssertTrue(feed.guide.contains("Read-only agenda"))
        let calendar = try XCTUnwrap(builtIn.first { $0.name == "Google Calendar" })
        XCTAssertEqual(calendar.id, "googlecalendar")
        XCTAssertTrue(calendar.secrets.isEmpty)
        XCTAssertTrue(calendar.setup.isEmpty)
        XCTAssertFalse(GmailAPI.scopes.contains { $0.contains("calendar") })
    }

    func testDiscoveryAndCalendarListThroughTheAgentRouter() throws {
        let f = Fixture()
        XCTAssertTrue(f.catalog().isEmpty)
        let connected = f.call("plugins", "connect", ["service": "my Google Calendar"])
        XCTAssertEqual((connected["result"] as? [String: Any])?["connected"] as? Bool, true)
        let catalog = f.catalog()
        XCTAssertEqual(Set(catalog.compactMap { $0["name"] as? String }), ["calendar_list_calendars", "calendar_list_events", "calendar_create_event", "calendar_update_event", "calendar_delete_event", "calendar_find_free_time"])
        XCTAssertEqual(catalog.filter { $0["rule"] as? String == "confirm" }.count, 3)
        f.apiReply = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/calendar/v3/users/me/calendarList")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(ChatGPTLoopback.parse(query: request.url?.query ?? "")["pageToken"], "page+2")
            return Fixture.json(["items": [["id": "work"]], "nextPageToken": "page3"])
        }
        let reply = f.eventTool("calendar_list_calendars", ["page_token": "page+2"])
        XCTAssertEqual((reply["result"] as? [String: Any])?["nextPageToken"] as? String, "page3")
        XCTAssertFalse(String(describing: reply).contains("Bearer"))
        XCTAssertTrue(f.confirmations.isEmpty)
    }

    func testRangeAndConfirmedEventChangesUseTheCorrectURLsAndBodies() throws {
        let f = Fixture()
        try f.connect().get()
        let range = ["calendar_id": "work/calendar#1", "start": start, "end": end]
        f.apiReply = { request in
            XCTAssertEqual(request.url?.host, "www.googleapis.com")
            XCTAssertTrue(request.url!.absoluteString.contains("/calendars/work%2Fcalendar%231/events"))
            return request.httpMethod == "DELETE" ? (204, Data()) : Fixture.json(["id": "event1"])
        }
        XCTAssertEqual(f.eventTool("calendar_list_events", range)["ok"] as? Bool, true)
        let query = ChatGPTLoopback.parse(query: try XCTUnwrap(f.requests.last?.url?.query))
        XCTAssertEqual(query["timeMin"], start)
        XCTAssertEqual(query["timeMax"], end)
        XCTAssertEqual(query["singleEvents"], "true")
        let create = range.merging(["title": "Design review", "location": "Room A"]) { _, value in value }
        XCTAssertEqual(f.eventTool("calendar_create_event", create)["ok"] as? Bool, true)
        var request = try XCTUnwrap(f.requests.last)
        XCTAssertEqual(request.httpMethod, "POST")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["start"] as? [String: String], ["dateTime": start])
        XCTAssertEqual(body["end"] as? [String: String], ["dateTime": end])
        XCTAssertEqual(body["summary"] as? String, "Design review")
        XCTAssertEqual(body["location"] as? String, "Room A")
        let update = ["calendar_id": "work/calendar#1", "event_id": "event1", "description": ""]
        XCTAssertEqual(f.eventTool("calendar_update_event", update)["ok"] as? Bool, true)
        request = try XCTUnwrap(f.requests.last)
        XCTAssertEqual(request.httpMethod, "PATCH")
        XCTAssertTrue(request.url!.path.hasSuffix("/events/event1"))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: String], ["description": ""])
        XCTAssertEqual((f.eventTool("calendar_delete_event", update)["result"] as? [String: Bool])?["deleted"], true)
        XCTAssertEqual(f.requests.last?.httpMethod, "DELETE")
        XCTAssertNil(f.requests.last?.httpBody)
        XCTAssertEqual(f.confirmations.map(\.script), ["calendar_create_event", "calendar_update_event", "calendar_delete_event"])
        XCTAssertFalse(f.confirmations.contains { $0.remembers })
        f.approve = false
        for (tool, input) in [("calendar_create_event", create), ("calendar_update_event", update), ("calendar_delete_event", update)] {
            XCTAssertTrue((f.eventTool(tool, input)["error"] as? String)?.contains("declined") == true)
        }
        XCTAssertEqual(f.requests.count, 4)
        XCTAssertFalse(f.eventTool("calendar_list_events", ["start": end, "end": start])["ok"] as? Bool ?? true)
        XCTAssertEqual(f.requests.count, 4)
    }

    func testFreeTimeIntersectsCalendarsAndRefusesIncompleteAvailability() throws {
        let f = Fixture()
        try f.connect().get()
        let input: [String: Any] = ["start": start, "end": end, "calendar_ids": ["primary", "work"]]
        f.apiReply = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/calendar/v3/freeBusy")
            let body = ToolArguments(request.httpBody ?? Data())
            XCTAssertEqual(body["items"] as? [[String: String]], [["id": "primary"], ["id": "work"]])
            XCTAssertEqual(body.string("timeMin"), self.start)
            XCTAssertEqual(body.string("timeMax"), self.end)
            return Fixture.json(["calendars": [
                "user@example.org": ["busy": [["start": "2026-12-03T07:00:00Z", "end": "2026-12-03T09:00:00Z"]]],
                "work": ["busy": [["start": "2026-12-03T08:30:00Z", "end": "2026-12-03T10:00:00.500Z"]]]
            ]])
        }
        let reply = f.eventTool("calendar_find_free_time", input)["result"] as? [String: Any]
        XCTAssertEqual(reply?["free"] as? [[String: String]], [["start": "2026-12-03T10:00:00.500Z", "end": "2026-12-03T11:00:00.000Z"]])
        f.apiReply = { _ in Fixture.json(["calendars": ["work": ["busy": []]]]) }
        XCTAssertEqual(f.eventTool("calendar_find_free_time", input)["ok"] as? Bool, false)
        f.apiReply = { _ in Fixture.json(["calendars": ["primary": ["busy": []], "work": ["errors": [["reason": "notFound"]]]]]) }
        XCTAssertTrue((f.eventTool("calendar_find_free_time", input)["error"] as? String)?.contains("notFound") == true)
    }

    func testDisconnectKeepsOtherGoogleAccessAndRevokesTheLastGrant() throws {
        let calendar = Fixture()
        try calendar.connect().get()
        let gmailCredential = try XCTUnwrap(calendar.stored)
        let gmail = GoogleAccount(service: "gmail", title: "Gmail", scopes: GmailAPI.scopes, client: { nil }, read: { gmailCredential }, write: { _ in XCTFail("Disconnect Calendar must not write the Gmail credential") })
        XCTAssertTrue(gmail.isSignedIn)
        try calendar.account.signOut(preserving: gmail).get()
        XCTAssertNil(calendar.stored)
        XCTAssertTrue(calendar.revoked.isEmpty)
        XCTAssertTrue(gmail.isSignedIn)
        XCTAssertTrue(calendar.catalog().isEmpty)
        try calendar.connect().get()
        try calendar.account.signOut().get()
        XCTAssertNil(calendar.stored)
        XCTAssertEqual(calendar.revoked, ["refresh"])
    }

    func testSwitchingAccountsDuringConfirmationCannotWriteToTheNewCalendar() throws {
        let f = Fixture()
        try f.connect().get()
        f.onConfirm = {
            f.now.addTimeInterval(30)
            if case let .failure(error) = f.connect() { XCTFail(error.message) }
        }
        let reply = f.eventTool("calendar_delete_event", ["event_id": "meeting"])
        XCTAssertTrue((reply["error"] as? String)?.contains("Google account changed") == true)
        XCTAssertEqual(f.confirmations.count, 1)
        XCTAssertTrue(f.requests.isEmpty)
        f.onConfirm = nil
    }

    func testTwoAPIRejectionsStopAfterOneRefreshAndAllowReconnect() throws {
        let f = Fixture()
        try f.connect().get()
        f.tokenReply = Fixture.json(["access_token": "renewed", "expires_in": 3600])
        f.apiReply = { _ in Fixture.json([:], status: 401) }
        var ended = false
        f.account.onSignInEnded = { ended = true }
        XCTAssertTrue((f.eventTool("calendar_list_calendars")["error"] as? String)?.contains("Reconnect") == true)
        XCTAssertEqual(f.requests.count, 2)
        XCTAssertEqual(f.exchanges.count, 2)
        XCTAssertTrue(ended)
        XCTAssertNil(f.stored)
        XCTAssertTrue(f.catalog().isEmpty)
    }

    func testExpiryAndAnAPI401RefreshOnceAndRevocationRemovesTools() throws {
        let f = Fixture()
        try f.connect().get()
        f.now.addTimeInterval(4000)
        f.tokenReply = Fixture.json(["access_token": "new", "refresh_token": "rotated", "expires_in": 3600])
        XCTAssertEqual(f.eventTool("calendar_list_calendars")["ok"] as? Bool, true)
        XCTAssertEqual(f.exchanges.last?["grant_type"], "refresh_token")
        XCTAssertEqual(f.exchanges.last?["refresh_token"], "refresh")
        var headers: [String] = []
        f.apiReply = { request in
            headers.append(request.value(forHTTPHeaderField: "Authorization")!)
            return Fixture.json([:], status: headers.count == 1 ? 401 : 200)
        }
        f.tokenReply = Fixture.json(["access_token": "newer", "expires_in": 3600])
        XCTAssertEqual(f.eventTool("calendar_list_calendars")["ok"] as? Bool, true)
        XCTAssertEqual(headers, ["Bearer new", "Bearer newer"])
        XCTAssertEqual(f.exchanges.last?["refresh_token"], "rotated")
        XCTAssertEqual(f.exchanges.count, 3)
        f.apiReply = { _ in nil }
        XCTAssertTrue((f.eventTool("calendar_list_calendars")["error"] as? String)?.contains("internet") == true)
        f.apiReply = { _ in Fixture.json(["error": ["message": "Calendar access denied"]], status: 403) }
        XCTAssertTrue((f.eventTool("calendar_list_calendars")["error"] as? String)?.contains("HTTP 403: Calendar access denied") == true)
        f.now.addTimeInterval(4000)
        f.tokenReply = Fixture.json(["error": "invalid_grant"], status: 400)
        XCTAssertTrue((f.eventTool("calendar_list_calendars")["error"] as? String)?.contains("Sign in with Google again") == true)
        XCTAssertNil(f.stored)
        XCTAssertTrue(f.catalog().isEmpty)
    }
}
