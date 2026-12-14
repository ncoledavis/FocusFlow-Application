import Foundation
@testable import FocusFlow

/// A calendar fixed to UTC so tests don't depend on the machine's time zone.
func makeUTCCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}

/// A date in UTC, e.g. `utcDate(2026, 11, 30, 9, 30)`. 30 November 2026 is a Monday.
func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
    return makeUTCCalendar().date(from: components) ?? Date(timeIntervalSince1970: 0)
}

func makeEvent(
    _ id: String,
    title: String? = nil,
    start: Date,
    end: Date? = nil,
    allDay: Bool = false
) -> CalendarEvent {
    CalendarEvent(
        id: id,
        title: title ?? "Event \(id)",
        startAt: start,
        endAt: end ?? start.addingTimeInterval(3_600),
        isAllDay: allDay
    )
}

/// A configurable `CalendarProvider` for service and view-model tests.
final class FakeCalendarProvider: CalendarProvider {
    let kind: CalendarProviderKind

    var access: CalendarAccess = .granted
    /// What requesting access does: the result, and whether it flips `access` to granted.
    var requestResult: Result<Bool, Error> = .success(true)
    var grantsOnRequest = true
    var fetchError: Error?

    /// The events to return for a request. Defaults to `events`, regardless of interval.
    var events: [CalendarEvent] = []
    var eventsFor: ((DateInterval) -> [CalendarEvent])?

    /// Lets a test hold a fetch open, to test responses that arrive out of order.
    var gate: ((DateInterval) async -> Void)?

    private(set) var fetchedIntervals: [DateInterval] = []
    private(set) var requestCount = 0

    init(kind: CalendarProviderKind) {
        self.kind = kind
    }

    func currentAccess() async -> CalendarAccess {
        access
    }

    func requestAccess() async throws -> Bool {
        requestCount += 1
        let granted = try requestResult.get()
        if granted && grantsOnRequest {
            access = .granted
        }
        return granted
    }

    func fetchEvents(in interval: DateInterval) async throws -> [CalendarEvent] {
        fetchedIntervals.append(interval)
        if let gate {
            await gate(interval)
        }
        if let fetchError {
            throw fetchError
        }
        return eventsFor?(interval) ?? events
    }
}

/// A `GoogleAuthorizing` that hands out whatever the test says.
@MainActor
final class FakeGoogleAuth: GoogleAuthorizing {
    var setupProblem: String?
    var silentToken: String?
    var signInResult: Result<String?, Error> = .success(nil)
    private(set) var signInCount = 0

    func silentAccessToken() async -> String? {
        silentToken
    }

    func signIn() async throws -> String? {
        signInCount += 1
        return try signInResult.get()
    }
}

/// An `HTTPLoading` that replays queued responses and records the requests.
final class FakeHTTP: HTTPLoading {
    enum Reply {
        case response(status: Int, body: String)
        case failure(Error)
    }

    var replies: [Reply] = []
    private(set) var requests: [URLRequest] = []

    func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        guard !replies.isEmpty else {
            throw URLError(.badServerResponse)
        }
        switch replies.removeFirst() {
        case .failure(let error):
            throw error
        case .response(let status, let body):
            let url = request.url ?? URL(fileURLWithPath: "/")
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
            return (Data(body.utf8), response ?? URLResponse())
        }
    }
}
