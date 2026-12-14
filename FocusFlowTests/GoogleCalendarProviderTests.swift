import XCTest
@testable import FocusFlow

/// The Google provider's own logic: the request it builds, how it reads replies, and how it
/// handles errors, paging and sign-in, with the network and Google Sign-In faked out.
@MainActor
final class GoogleCalendarProviderTests: XCTestCase {

    private let calendar = makeUTCCalendar()
    private let day = DateInterval(start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 1))

    private let page = """
    {
      "summary": "alice@example.com",
      "items": [
        { "id": "timed", "status": "confirmed", "summary": "Study group",
          "start": { "dateTime": "2026-11-30T09:00:00-08:00" }, "end": { "dateTime": "2026-11-30T10:30:00-08:00" } },
        { "id": "allday", "summary": "Reading week",
          "start": { "date": "2026-11-30" }, "end": { "date": "2026-12-02" } },
        { "id": "gone", "status": "cancelled", "summary": "Cancelled thing",
          "start": { "dateTime": "2026-11-30T12:00:00Z" }, "end": { "dateTime": "2026-11-30T13:00:00Z" } },
        { "id": "untitled", "start": { "dateTime": "2026-11-30T14:00:00.500Z" }, "end": { "dateTime": "2026-11-30T15:00:00Z" } },
        { "id": "no-end", "summary": "Broken", "start": { "dateTime": "2026-11-30T16:00:00Z" } }
      ]
    }
    """

    private func makeProvider(auth: FakeGoogleAuth? = nil, http: FakeHTTP? = nil) -> GoogleCalendarProvider {
        GoogleCalendarProvider(auth: auth ?? FakeGoogleAuth(), http: http ?? FakeHTTP(), calendar: calendar)
    }

    /// A one-event page of the Calendar API's reply, for the paging tests.
    private func singleEventPage(id: String, hour: Int, next: String? = nil) -> String {
        let token = next.map { #", "nextPageToken": "\#($0)""# } ?? ""
        return """
        { "items": [ { "id": "\(id)", "summary": "\(id)",
          "start": { "dateTime": "2026-11-30T\(hour):00:00Z" }, "end": { "dateTime": "2026-11-30T\(hour + 1):00:00Z" } } ]\(token) }
        """
    }

    private func makeResponse(_ status: Int, _ body: String) -> (Data, URLResponse) {
        let url = URL(fileURLWithPath: "/")
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) ?? URLResponse())
    }

    private func parse(_ status: Int, _ body: String) throws -> (events: [CalendarEvent], nextPageToken: String?) {
        let (data, response) = makeResponse(status, body)
        return try GoogleCalendarProvider.parsePage(data: data, response: response, calendar: calendar)
    }

    // MARK: - Request

    func testRequestAsksForExpandedEventsInTheIntervalWithTheToken() throws {
        let request = try GoogleCalendarProvider.makeRequest(
            calendarID: "primary", interval: day, pageToken: nil, accessToken: "token-123"
        )

        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "www.googleapis.com")
        XCTAssertEqual(components.path, "/calendar/v3/calendars/primary/events")
        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["timeMin"], "2026-11-30T00:00:00Z")
        XCTAssertEqual(query["timeMax"], "2026-12-01T00:00:00Z")
        XCTAssertEqual(query["singleEvents"], "true")
        XCTAssertEqual(query["orderBy"], "startTime")
        XCTAssertEqual(query["maxResults"], "250")
        XCTAssertNotNil(query["fields"])
        XCTAssertNil(query["pageToken"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-123")
    }

    func testRequestIncludesThePageTokenForLaterPages() throws {
        let request = try GoogleCalendarProvider.makeRequest(
            calendarID: "primary", interval: day, pageToken: "next-1", accessToken: "t"
        )

        XCTAssertTrue(try XCTUnwrap(request.url?.absoluteString).contains("pageToken=next-1"))
    }

    func testCalendarIDsArePercentEncodedInThePath() throws {
        let email = try GoogleCalendarProvider.makeRequest(calendarID: "me@example.com", interval: day, pageToken: nil, accessToken: "t")
        let odd = try GoogleCalendarProvider.makeRequest(calendarID: "a/b c", interval: day, pageToken: nil, accessToken: "t")

        XCTAssertTrue(try XCTUnwrap(email.url?.path).contains("/calendars/me@example.com/events"))
        XCTAssertTrue(try XCTUnwrap(odd.url?.absoluteString).contains("/calendars/a%2Fb%20c/events"))
    }

    // MARK: - Reading a page

    func testReadsTimedEventsWithTheirOffsets() throws {
        let events = try parse(200, page).events
        let timed = try XCTUnwrap(events.first { $0.id == "timed" })

        XCTAssertEqual(timed.title, "Study group")
        XCTAssertEqual(timed.startAt, utcDate(2026, 11, 30, 17))     // 09:00 at -08:00
        XCTAssertEqual(timed.endAt, utcDate(2026, 11, 30, 18, 30))
        XCTAssertFalse(timed.isAllDay)
        XCTAssertEqual(timed.calendarName, "alice@example.com")
    }

    func testReadsAllDayEventsWithAnExclusiveEnd() throws {
        let events = try parse(200, page).events
        let allDay = try XCTUnwrap(events.first { $0.id == "allday" })

        XCTAssertTrue(allDay.isAllDay)
        XCTAssertEqual(allDay.startAt, utcDate(2026, 11, 30))
        XCTAssertEqual(allDay.endAt, utcDate(2026, 12, 2), "Google already gives the day after the last day")
    }

    func testSkipsCancelledAndIncompleteEvents() throws {
        let ids = try parse(200, page).events.map(\.id)

        XCTAssertEqual(ids, ["timed", "allday", "untitled"])
    }

    func testUntitledEventsGetAPlaceholderAndFractionalSecondsAreAccepted() throws {
        let events = try parse(200, page).events
        let untitled = try XCTUnwrap(events.first { $0.id == "untitled" })

        XCTAssertEqual(untitled.title, "(No title)")
        XCTAssertEqual(untitled.startAt.timeIntervalSince(utcDate(2026, 11, 30, 14)), 0.5, accuracy: 0.001)
    }

    func testReturnsTheNextPageToken() throws {
        let result = try parse(200, #"{ "items": [], "nextPageToken": "abc" }"#)

        XCTAssertEqual(result.nextPageToken, "abc")
        XCTAssertTrue(result.events.isEmpty)
    }

    func testAnEmptyCalendarIsNotAnError() throws {
        XCTAssertTrue(try parse(200, "{}").events.isEmpty)
    }

    func testParsingDateTimes() {
        XCTAssertEqual(GoogleCalendarProvider.parseDateTime("2026-11-30T12:00:00Z"), utcDate(2026, 11, 30, 12))
        XCTAssertEqual(GoogleCalendarProvider.parseDateTime("2026-11-30T12:00:00+01:00"), utcDate(2026, 11, 30, 11))
        XCTAssertNotNil(GoogleCalendarProvider.parseDateTime("2026-11-30T12:00:00.123Z"))
        XCTAssertNil(GoogleCalendarProvider.parseDateTime("not a date"))
    }

    // MARK: - Error replies

    func testAnExpiredTokenMeansSignInAgain() {
        XCTAssertThrowsError(try parse(401, #"{ "error": { "message": "Invalid Credentials" } }"#)) { error in
            XCTAssertEqual(error as? CalendarError, .notSignedIn)
        }
    }

    func testACalendarAPIThatIsTurnedOffExplainsHowToEnableIt() {
        let body = """
        { "error": { "code": 403, "message": "Google Calendar API has not been used in project 1 before.",
                     "errors": [ { "reason": "accessNotConfigured" } ] } }
        """

        XCTAssertThrowsError(try parse(403, body)) { error in
            guard case .notConfigured(let message) = error as? CalendarError else { return XCTFail("Got \(error)") }
            XCTAssertTrue(message.contains("Google Calendar API"))
            XCTAssertTrue(message.contains("enable"))
        }
    }

    func testMissingPermissionIsAccessDenied() {
        let body = #"{ "error": { "message": "Insufficient Permission", "errors": [ { "reason": "insufficientPermissions" } ] } }"#

        XCTAssertThrowsError(try parse(403, body)) { error in
            XCTAssertEqual(error as? CalendarError, .accessDenied)
        }
    }

    func testOtherForbiddenAndServerErrorsCarryTheStatusAndMessage() {
        XCTAssertThrowsError(try parse(403, #"{ "error": { "message": "Rate limit" } }"#)) { error in
            XCTAssertEqual(error as? CalendarError, .server(status: 403, message: "Rate limit"))
        }
        XCTAssertThrowsError(try parse(503, "not json")) { error in
            XCTAssertEqual(error as? CalendarError, .server(status: 503, message: nil))
        }
    }

    func testAnUnreadableSuccessReplyIsAnInvalidResponse() {
        XCTAssertThrowsError(try parse(200, "<html>oops</html>")) { error in
            XCTAssertEqual(error as? CalendarError, .invalidResponse)
        }
        XCTAssertThrowsError(try GoogleCalendarProvider.parsePage(
            data: Data(), response: URLResponse(), calendar: calendar
        )) { error in
            XCTAssertEqual(error as? CalendarError, .invalidResponse)
        }
    }

    // MARK: - Access

    func testAccessIsUnavailableWhenGoogleIsNotSetUp() async {
        let auth = FakeGoogleAuth()
        auth.setupProblem = "Add a client ID."

        let access = await makeProvider(auth: auth).currentAccess()

        XCTAssertEqual(access, .unavailable("Add a client ID."))
    }

    func testAccessIsGrantedOnceSignedIn() async {
        let auth = FakeGoogleAuth()
        auth.silentToken = "t"
        let signedIn = await makeProvider(auth: auth).currentAccess()
        auth.silentToken = nil
        let signedOut = await makeProvider(auth: auth).currentAccess()

        XCTAssertEqual(signedIn, .granted)
        XCTAssertEqual(signedOut, .notDetermined)
    }

    func testRequestingAccessWhenNotSetUpThrows() async {
        let auth = FakeGoogleAuth()
        auth.setupProblem = "Add a client ID."

        do {
            _ = try await makeProvider(auth: auth).requestAccess()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CalendarError, .notConfigured("Add a client ID."))
        }
        XCTAssertEqual(auth.signInCount, 0)
    }

    func testRequestingAccessWhenAlreadySignedInDoesNotShowSignIn() async throws {
        let auth = FakeGoogleAuth()
        auth.silentToken = "t"

        let granted = try await makeProvider(auth: auth).requestAccess()

        XCTAssertTrue(granted)
        XCTAssertEqual(auth.signInCount, 0)
    }

    func testRequestingAccessSignsInAndReportsTheOutcome() async throws {
        let auth = FakeGoogleAuth()
        auth.signInResult = .success("fresh-token")
        let signedIn = try await makeProvider(auth: auth).requestAccess()
        auth.signInResult = .success(nil)   // cancelled, or didn't allow calendar access
        let cancelled = try await makeProvider(auth: auth).requestAccess()

        XCTAssertTrue(signedIn)
        XCTAssertFalse(cancelled)
        XCTAssertEqual(auth.signInCount, 2)
    }

    func testRequestingAccessPassesSignInErrorsThrough() async {
        let auth = FakeGoogleAuth()
        auth.signInResult = .failure(CalendarError.network("down"))

        do {
            _ = try await makeProvider(auth: auth).requestAccess()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CalendarError, .network("down"))
        }
    }

    // MARK: - Fetching

    func testFetchingWithoutSigningInThrows() async {
        do {
            _ = try await makeProvider().fetchEvents(in: day)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CalendarError, .notSignedIn)
        }
    }

    func testFetchingWhenNotSetUpThrows() async {
        let auth = FakeGoogleAuth()
        auth.setupProblem = "Add a client ID."

        do {
            _ = try await makeProvider(auth: auth).fetchEvents(in: day)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CalendarError, .notConfigured("Add a client ID."))
        }
    }

    func testFetchingReadsEventsWithTheSignedInToken() async throws {
        let auth = FakeGoogleAuth()
        auth.silentToken = "good-token"
        let http = FakeHTTP()
        http.replies = [.response(status: 200, body: page)]

        let events = try await makeProvider(auth: auth, http: http).fetchEvents(in: day)

        XCTAssertEqual(events.map(\.id), ["timed", "allday", "untitled"])
        XCTAssertEqual(http.requests.count, 1)
        XCTAssertEqual(http.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer good-token")
    }

    func testFetchingFollowsNextPageTokens() async throws {
        let auth = FakeGoogleAuth()
        auth.silentToken = "t"
        let http = FakeHTTP()
        http.replies = [
            .response(status: 200, body: singleEventPage(id: "one", hour: 9, next: "p2")),
            .response(status: 200, body: singleEventPage(id: "two", hour: 11))
        ]

        let events = try await makeProvider(auth: auth, http: http).fetchEvents(in: day)

        XCTAssertEqual(events.map(\.id), ["one", "two"])
        XCTAssertEqual(http.requests.count, 2)
        XCTAssertFalse(try XCTUnwrap(http.requests.first?.url?.absoluteString).contains("pageToken"))
        XCTAssertTrue(try XCTUnwrap(http.requests.last?.url?.absoluteString).contains("pageToken=p2"))
    }

    func testPagingStopsAtASafetyLimit() async throws {
        let auth = FakeGoogleAuth()
        auth.silentToken = "t"
        let http = FakeHTTP()
        http.replies = Array(repeating: .response(status: 200, body: #"{ "items": [], "nextPageToken": "again" }"#), count: 50)

        _ = try await makeProvider(auth: auth, http: http).fetchEvents(in: day)

        XCTAssertEqual(http.requests.count, 10)
    }

    func testNetworkFailuresAreReportedAsNetworkErrors() async {
        let auth = FakeGoogleAuth()
        auth.silentToken = "t"
        let http = FakeHTTP()
        http.replies = [.failure(URLError(.notConnectedToInternet))]

        do {
            _ = try await makeProvider(auth: auth, http: http).fetchEvents(in: day)
            XCTFail("Expected an error")
        } catch let CalendarError.network(message) {
            XCTAssertFalse(message.isEmpty)
        } catch {
            XCTFail("Got \(error)")
        }
    }

    func testAnErrorStatusFromTheServerIsThrown() async {
        let auth = FakeGoogleAuth()
        auth.silentToken = "t"
        let http = FakeHTTP()
        http.replies = [.response(status: 401, body: "{}")]

        do {
            _ = try await makeProvider(auth: auth, http: http).fetchEvents(in: day)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CalendarError, .notSignedIn)
        }
    }

    // MARK: - Google Sign-In setup checks

    func testClientIDsMapToTheirReversedURLScheme() {
        XCTAssertEqual(
            GoogleSignInAuthorizer.reversedClientID(from: "123-abc.apps.googleusercontent.com"),
            "com.googleusercontent.apps.123-abc"
        )
        XCTAssertNil(GoogleSignInAuthorizer.reversedClientID(from: "not-a-google-client-id"))
        XCTAssertNil(GoogleSignInAuthorizer.reversedClientID(from: ".apps.googleusercontent.com"))
    }

    func testSetupNeedsAClientIDAndAMatchingURLScheme() {
        let good = "com.googleusercontent.apps.123-abc"

        let noClientID = GoogleSignInAuthorizer.setupProblem(clientID: nil, registeredSchemes: [good])
        XCTAssertTrue(noClientID?.contains("GoogleService-Info.plist") == true)

        let wrongScheme = GoogleSignInAuthorizer.setupProblem(
            clientID: "123-abc.apps.googleusercontent.com",
            registeredSchemes: ["com.googleusercontent.apps.not-configured"]
        )
        XCTAssertTrue(wrongScheme?.contains("GOOGLE_REVERSED_CLIENT_ID") == true)

        XCTAssertNil(GoogleSignInAuthorizer.setupProblem(clientID: "123-abc.apps.googleusercontent.com", registeredSchemes: [good]))
    }
}

/// What the app declares to the system.
final class AppConfigurationTests: XCTestCase {

    func testTheAppExplainsWhyItReadsTheCalendar() {
        let text = Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") as? String

        XCTAssertFalse(text?.isEmpty ?? true, "Without this, asking for calendar access crashes the app")
    }

    func testTheAppRegistersAGoogleSignInURLScheme() {
        let schemes = GoogleSignInAuthorizer.urlSchemesInInfoPlist()

        XCTAssertTrue(schemes.contains { $0.hasPrefix("com.googleusercontent.apps.") }, "Schemes: \(schemes)")
    }
}
