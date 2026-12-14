import Foundation

/// Loads a request. `URLSession` does this in production; tests substitute a fake.
protocol HTTPLoading {
    func load(_ request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: HTTPLoading {
    func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await data(for: request)
    }
}

/// Gets a Google access token that can read the user's calendar. The real
/// implementation wraps Google Sign-In (`GoogleSignInAuthorizer`).
@MainActor
protocol GoogleAuthorizing {
    /// Why Google can't be used yet (missing client ID, missing URL scheme), or
    /// nil when it's set up.
    var setupProblem: String? { get }

    /// A valid access token if the user already signed in and allowed calendar
    /// access, refreshed if it was close to expiring. Never shows any UI.
    func silentAccessToken() async -> String?

    /// Shows Google's sign-in and returns an access token. Returns nil if the
    /// user cancelled or didn't allow calendar access.
    func signIn() async throws -> String?
}

/// Reads the user's primary Google calendar, read-only, through the Calendar
/// REST API (`calendar.readonly` scope).
final class GoogleCalendarProvider: CalendarProvider {

    let kind: CalendarProviderKind = .google

    private let auth: GoogleAuthorizing
    private let http: HTTPLoading
    private let calendarID: String
    private let calendar: Calendar

    /// A safety stop on paging; 10 pages of 250 is far more than a day or week.
    private let maxPages = 10

    init(
        auth: GoogleAuthorizing,
        http: HTTPLoading = URLSession.shared,
        calendarID: String = "primary",
        calendar: Calendar = .current
    ) {
        self.auth = auth
        self.http = http
        self.calendarID = calendarID
        self.calendar = calendar
    }

    // MARK: - Access

    func currentAccess() async -> CalendarAccess {
        if let problem = await auth.setupProblem {
            return .unavailable(problem)
        }
        return await auth.silentAccessToken() != nil ? .granted : .notDetermined
    }

    func requestAccess() async throws -> Bool {
        if let problem = await auth.setupProblem {
            throw CalendarError.notConfigured(problem)
        }
        if await auth.silentAccessToken() != nil {
            return true
        }
        return try await auth.signIn() != nil
    }

    // MARK: - Reading

    func fetchEvents(in interval: DateInterval) async throws -> [CalendarEvent] {
        if let problem = await auth.setupProblem {
            throw CalendarError.notConfigured(problem)
        }
        guard let token = await auth.silentAccessToken() else {
            throw CalendarError.notSignedIn
        }

        var events: [CalendarEvent] = []
        var pageToken: String?
        for _ in 0..<maxPages {
            let request = try Self.makeRequest(
                calendarID: calendarID, interval: interval, pageToken: pageToken, accessToken: token
            )
            let (data, response) = try await load(request)
            let page = try Self.parsePage(data: data, response: response, calendar: calendar)
            events.append(contentsOf: page.events)
            guard let next = page.nextPageToken else { break }
            pageToken = next
        }
        return events
    }

    private func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await http.load(request)
        } catch let error as URLError {
            throw CalendarError.network(error.localizedDescription)
        }
    }

    // MARK: - Request

    private static let calendarIDAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "@._-"))

    /// `GET /calendar/v3/calendars/{id}/events`, with recurring events expanded
    /// into single occurrences and only the fields the app uses.
    static func makeRequest(
        calendarID: String,
        interval: DateInterval,
        pageToken: String?,
        accessToken: String
    ) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.googleapis.com"
        let encodedID = calendarID.addingPercentEncoding(withAllowedCharacters: calendarIDAllowed) ?? calendarID
        components.percentEncodedPath = "/calendar/v3/calendars/\(encodedID)/events"

        let formatter = ISO8601DateFormatter()   // UTC, e.g. 2026-11-30T08:00:00Z
        var items = [
            URLQueryItem(name: "timeMin", value: formatter.string(from: interval.start)),
            URLQueryItem(name: "timeMax", value: formatter.string(from: interval.end)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "250"),
            URLQueryItem(name: "fields", value: "summary,nextPageToken,items(id,status,summary,start,end)")
        ]
        if let pageToken {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        components.queryItems = items

        guard let url = components.url else { throw CalendarError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    // MARK: - Response

    /// Turns one page of the API's reply into events, or throws the right error
    /// for a failed request.
    static func parsePage(
        data: Data,
        response: URLResponse,
        calendar: Calendar
    ) throws -> (events: [CalendarEvent], nextPageToken: String?) {
        guard let http = response as? HTTPURLResponse else { throw CalendarError.invalidResponse }

        switch http.statusCode {
        case 200..<300:
            break
        case 401:
            throw CalendarError.notSignedIn
        case 403:
            throw forbiddenError(from: data)
        default:
            throw CalendarError.server(status: http.statusCode, message: apiMessage(from: data))
        }

        guard let decoded = try? JSONDecoder().decode(GoogleEventsResponse.self, from: data) else {
            throw CalendarError.invalidResponse
        }
        let events = (decoded.items ?? []).compactMap { map($0, calendarName: decoded.summary, calendar: calendar) }
        return (events, decoded.nextPageToken)
    }

    private static func map(
        _ item: GoogleEventItem,
        calendarName: String?,
        calendar: Calendar
    ) -> CalendarEvent? {
        guard item.status != "cancelled",
              let startField = item.start, let endField = item.end,
              let start = date(from: startField, calendar: calendar),
              let end = date(from: endField, calendar: calendar) else { return nil }

        let title = item.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return CalendarEvent(
            id: item.id,
            title: title.isEmpty ? "(No title)" : title,
            startAt: start,
            endAt: end,
            // Timed events have `dateTime`; all-day events have only `date`.
            isAllDay: startField.dateTime == nil && startField.date != nil,
            calendarName: calendarName
        )
    }

    /// An all-day `date` ("2026-11-30") is midnight in the user's time zone. For
    /// an all-day event's end, Google already gives the day *after* the last day,
    /// which is the exclusive end `CalendarEvent` uses.
    private static func date(from field: GoogleEventTime, calendar: Calendar) -> Date? {
        if let dateTime = field.dateTime {
            return parseDateTime(dateTime)
        }
        if let day = field.date {
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.date(from: day)
        }
        return nil
    }

    /// RFC 3339 with an offset, with or without fractional seconds.
    static func parseDateTime(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    // MARK: - Errors

    private static func apiMessage(from data: Data) -> String? {
        (try? JSONDecoder().decode(GoogleAPIError.self, from: data))?.error?.message
    }

    private static func forbiddenError(from data: Data) -> CalendarError {
        let body = (try? JSONDecoder().decode(GoogleAPIError.self, from: data))?.error
        let reasons = (body?.errors ?? []).compactMap(\.reason)
        let message = body?.message ?? ""

        if reasons.contains("accessNotConfigured")
            || message.contains("has not been used in project")
            || message.contains("is disabled") {
            return .notConfigured(
                "The Google Calendar API isn't turned on for this Google Cloud project. "
                    + "In the Google Cloud console open APIs & Services > Library, search for "
                    + "\"Google Calendar API\", and enable it."
            )
        }
        if reasons.contains("insufficientPermissions") {
            return .accessDenied
        }
        return .server(status: 403, message: body?.message)
    }
}

// MARK: - JSON shapes (only the fields requested with `fields=`)

private struct GoogleEventsResponse: Decodable {
    var summary: String?
    var nextPageToken: String?
    var items: [GoogleEventItem]?
}

private struct GoogleEventItem: Decodable {
    var id: String
    var status: String?
    var summary: String?
    var start: GoogleEventTime?
    var end: GoogleEventTime?
}

/// Timed events have `dateTime`; all-day events have only `date`.
private struct GoogleEventTime: Decodable {
    var date: String?
    var dateTime: String?
}

private struct GoogleAPIError: Decodable {
    var error: GoogleAPIErrorBody?
}

private struct GoogleAPIErrorBody: Decodable {
    var message: String?
    var errors: [GoogleAPIErrorDetail]?
}

private struct GoogleAPIErrorDetail: Decodable {
    var reason: String?
}
