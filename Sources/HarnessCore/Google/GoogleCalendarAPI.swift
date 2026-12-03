import Foundation

final class GoogleCalendarAPI {
    static let scopes = ["calendar.calendarlist.readonly", "calendar.events", "calendar.events.freebusy"].map { "https://www.googleapis.com/auth/" + $0 }
    let account: GoogleAccount
    private let fetch: GoogleAccount.Fetch

    init(account: GoogleAccount, fetch: @escaping GoogleAccount.Fetch = LLMKeyValidator.urlSessionFetch) {
        self.account = account
        self.fetch = fetch
    }

    func request(_ method: String, path: [String], query: [String: String] = [:], body: [String: Any]? = nil, approvedConnection: Date? = nil) throws -> [String: Any] {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.googleapis.com"
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~@")
        let segments = try path.map { segment -> String in
            guard !segment.isEmpty, segment != ".", segment != "..", let encoded = segment.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw HarnessFailure("A valid calendar or event ID is required.")
            }
            return encoded
        }
        components.percentEncodedPath = "/calendar/v3/" + segments.joined(separator: "/")
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw HarnessFailure("Invalid Calendar request.") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for attempt in 0...1 {
            let token = try account.accessToken().get()
            if let approvedConnection, approvedConnection != account.credentials?.connectedAt {
                throw HarnessFailure("The connected Google account changed. Request the calendar change again.")
            }
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            guard let response = fetch(request) else {
                throw HarnessFailure("Couldn't reach Google Calendar. Check your internet connection.")
            }
            if response.status == 401 {
                if attempt == 0 {
                    account.expireAccessToken(rejected: token)
                    continue
                }
                try account.endSignIn(rejected: token)
                throw HarnessFailure("Google Calendar rejected the renewed sign-in. Reconnect Google Calendar in Dictator → Plugins.")
            }
            if response.status == 204 { return [:] }
            let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
            guard (200..<300).contains(response.status) else {
                let reason = (object?["error"] as? [String: Any])?["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.status)
                throw HarnessFailure("Google Calendar returned HTTP \(response.status): \(reason)")
            }
            guard let object else { throw HarnessFailure("Google Calendar returned an unreadable response.") }
            return object
        }
        throw HarnessFailure(account.signInAgain)
    }

    static func instant(_ text: String) -> Date? {
        guard text.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)\z"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: text)
    }

    static func range(_ arguments: ToolArguments) throws -> DateInterval {
        guard let start = instant(arguments.trimmed("start")), let end = instant(arguments.trimmed("end")), end > start else {
            throw HarnessFailure("Use start and end timestamps with a time zone. End must be after start.")
        }
        return DateInterval(start: start, end: end)
    }

    static func calendarIDs(_ arguments: ToolArguments) throws -> [String] {
        guard let ids = (arguments["calendar_ids"] ?? ["primary"]) as? [String],
              (1...50).contains(ids.count), ids.allSatisfy({ !$0.isEmpty }), Set(ids).count == ids.count else {
            throw HarnessFailure("Choose between 1 and 50 distinct calendar IDs.")
        }
        return ids
    }

    func freeTime(_ arguments: ToolArguments) throws -> [String: Any] {
        let range = try Self.range(arguments)
        let ids = try Self.calendarIDs(arguments)
        let response = try request("POST", path: ["freeBusy"], body: [
            "timeMin": arguments.trimmed("start"), "timeMax": arguments.trimmed("end"), "items": ids.map { ["id": $0] }
        ])
        guard let calendars = response["calendars"] as? [String: [String: Any]], calendars.count == ids.count,
              ids.allSatisfy({ $0 == "primary" || calendars[$0] != nil }) else {
            throw HarnessFailure("Google Calendar didn't return availability for every requested calendar.")
        }
        var busy: [DateInterval] = []
        for (id, calendar) in calendars {
            if let error = (calendar["errors"] as? [[String: Any]])?.first {
                throw HarnessFailure("Couldn't check availability for \(id): \(error["reason"] as? String ?? "unknown error").")
            }
            guard let blocks = calendar["busy"] as? [[String: String]] else {
                throw HarnessFailure("Google Calendar didn't return busy times for \(id).")
            }
            for block in blocks {
                guard let start = block["start"].flatMap(Self.instant), let end = block["end"].flatMap(Self.instant), end > start else {
                    throw HarnessFailure("Google Calendar returned an invalid busy interval for \(id).")
                }
                busy.append(DateInterval(start: start, end: end))
            }
        }
        return Self.freeIntervals(in: range, busy: busy)
    }

    static func freeIntervals(in range: DateInterval, busy: [DateInterval]) -> [String: Any] {
        var free: [[String: String]] = []
        let format = ISO8601DateFormatter()
        format.formatOptions.insert(.withFractionalSeconds)
        var cursor = range.start
        for block in busy.sorted(by: { $0.start < $1.start }) {
            guard block.end > cursor, block.start < range.end, block.duration > 0 else { continue }
            if cursor < block.start {
                free.append(["start": format.string(from: cursor), "end": format.string(from: block.start)])
            }
            cursor = min(range.end, max(cursor, block.end))
        }
        if cursor < range.end { free.append(["start": format.string(from: cursor), "end": format.string(from: range.end)]) }
        return ["free": free]
    }
}
