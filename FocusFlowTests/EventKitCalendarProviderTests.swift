import XCTest
import EventKit
@testable import FocusFlow

/// Mapping and access rules, with no calendar involved.
final class EventKitMappingTests: XCTestCase {

    private let calendar = makeUTCCalendar()

    private func values(
        id: String = "abc",
        title: String? = "Dentist",
        start: Date,
        end: Date,
        allDay: Bool = false,
        calendarName: String? = "Personal"
    ) -> EventKitCalendarProvider.EventValues {
        .init(identifier: id, title: title, start: start, end: end, isAllDay: allDay, calendarName: calendarName)
    }

    func testATimedEventKeepsItsTimesAndCalendarName() {
        let event = EventKitCalendarProvider.makeEvent(
            from: values(start: utcDate(2026, 11, 30, 15), end: utcDate(2026, 11, 30, 16)), calendar: calendar
        )

        XCTAssertEqual(event.title, "Dentist")
        XCTAssertEqual(event.startAt, utcDate(2026, 11, 30, 15))
        XCTAssertEqual(event.endAt, utcDate(2026, 11, 30, 16))
        XCTAssertFalse(event.isAllDay)
        XCTAssertEqual(event.calendarName, "Personal")
    }

    func testEachOccurrenceOfARecurringEventGetsItsOwnID() {
        // EventKit reports the same identifier for every occurrence.
        let first = EventKitCalendarProvider.makeEvent(
            from: values(id: "weekly", start: utcDate(2026, 11, 30, 9), end: utcDate(2026, 11, 30, 10)), calendar: calendar
        )
        let second = EventKitCalendarProvider.makeEvent(
            from: values(id: "weekly", start: utcDate(2026, 12, 7, 9), end: utcDate(2026, 12, 7, 10)), calendar: calendar
        )

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertTrue(first.id.hasPrefix("weekly@"))
    }

    func testBlankTitlesGetAPlaceholder() {
        let nilTitle = EventKitCalendarProvider.makeEvent(
            from: values(title: nil, start: utcDate(2026, 11, 30, 9), end: utcDate(2026, 11, 30, 10)), calendar: calendar
        )
        let blank = EventKitCalendarProvider.makeEvent(
            from: values(title: "   ", start: utcDate(2026, 11, 30, 9), end: utcDate(2026, 11, 30, 10)), calendar: calendar
        )

        XCTAssertEqual(nilTitle.title, "(No title)")
        XCTAssertEqual(blank.title, "(No title)")
    }

    func testTitlesAreTrimmed() {
        let event = EventKitCalendarProvider.makeEvent(
            from: values(title: "  Standup \n", start: utcDate(2026, 11, 30, 9), end: utcDate(2026, 11, 30, 10)),
            calendar: calendar
        )

        XCTAssertEqual(event.title, "Standup")
    }

    func testAnAllDayEventEndingAt2359BecomesAMidnightToMidnightEvent() {
        let event = EventKitCalendarProvider.makeEvent(
            from: values(start: utcDate(2026, 11, 30), end: utcDate(2026, 11, 30, 23, 59), allDay: true), calendar: calendar
        )

        XCTAssertTrue(event.isAllDay)
        XCTAssertEqual(event.startAt, utcDate(2026, 11, 30))
        XCTAssertEqual(event.endAt, utcDate(2026, 12, 1))
    }

    func testAMultiDayAllDayEventRunsThroughTheEndOfItsLastDay() {
        let event = EventKitCalendarProvider.makeEvent(
            from: values(start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 2, 23, 59), allDay: true), calendar: calendar
        )

        XCTAssertEqual(event.startAt, utcDate(2026, 11, 30))
        XCTAssertEqual(event.endAt, utcDate(2026, 12, 3))
    }

    func testAnAllDayEndAlreadyAtMidnightIsLeftAlone() {
        let event = EventKitCalendarProvider.makeEvent(
            from: values(start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 1), allDay: true), calendar: calendar
        )

        XCTAssertEqual(event.endAt, utcDate(2026, 12, 1))
    }

    func testAZeroLengthAllDayEventStillCoversItsDay() {
        let event = EventKitCalendarProvider.makeEvent(
            from: values(start: utcDate(2026, 11, 30), end: utcDate(2026, 11, 30), allDay: true), calendar: calendar
        )

        XCTAssertEqual(event.endAt, utcDate(2026, 12, 1))
    }

    func testAllDayStartsAtMidnightEvenIfEventKitReportsALaterTime() {
        let event = EventKitCalendarProvider.makeEvent(
            from: values(start: utcDate(2026, 11, 30, 5), end: utcDate(2026, 11, 30, 23, 59), allDay: true), calendar: calendar
        )

        XCTAssertEqual(event.startAt, utcDate(2026, 11, 30))
    }

    // MARK: - Access

    func testAccessStatusesMapToWhatTheScreenNeeds() {
        XCTAssertEqual(EventKitCalendarProvider.access(for: .notDetermined), .notDetermined)
        XCTAssertEqual(EventKitCalendarProvider.access(for: .fullAccess), .granted)
        XCTAssertEqual(EventKitCalendarProvider.access(for: .denied), .denied)
        XCTAssertEqual(EventKitCalendarProvider.access(for: .writeOnly), .denied, "Write-only can't read events")
        if case .unavailable(let message) = EventKitCalendarProvider.access(for: .restricted) {
            XCTAssertTrue(message.contains("restricted"))
        } else {
            XCTFail("Restricted should be unavailable")
        }
    }
}

/// Reads a real event store on the simulator. It needs calendar access for the app, so it
/// skips itself unless that's been granted:
///
///     xcrun simctl privacy booted grant calendar com.focusflow.app
final class EventKitIntegrationTests: XCTestCase {

    private let store = EKEventStore()

    private func requireAccess() throws -> EKCalendar {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            throw XCTSkip("Calendar access isn't granted to the app. Run: xcrun simctl privacy booted grant calendar com.focusflow.app")
        }
        guard let calendar = store.defaultCalendarForNewEvents else {
            throw XCTSkip("This device has no default calendar for new events.")
        }
        return calendar
    }

    private func save(_ event: EKEvent, span: EKSpan = .thisEvent) throws {
        try store.save(event, span: span, commit: true)
    }

    func testReportsFullAccessAndReadsATimedEvent() async throws {
        let calendar = try requireAccess()
        let provider = EventKitCalendarProvider(store: store)
        let access = await provider.currentAccess()
        XCTAssertEqual(access, .granted)

        let title = "FocusFlow test \(UUID().uuidString)"
        let start = Date().addingTimeInterval(10 * 86_400)
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = start.addingTimeInterval(1_800)
        event.calendar = calendar
        try save(event)
        defer { try? store.remove(event, span: .thisEvent, commit: true) }

        let found = try await provider.fetchEvents(
            in: DateInterval(start: start.addingTimeInterval(-600), end: start.addingTimeInterval(3_600))
        ).first { $0.title == title }

        let mapped = try XCTUnwrap(found, "The event we just saved should be read back")
        XCTAssertEqual(mapped.startAt.timeIntervalSince1970, start.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(mapped.endAt.timeIntervalSince1970, start.addingTimeInterval(1_800).timeIntervalSince1970, accuracy: 1)
        XCTAssertFalse(mapped.isAllDay)
        XCTAssertEqual(mapped.calendarName, calendar.title)
    }

    func testAnAllDayEventComesBackAsMidnightToMidnight() async throws {
        let calendar = try requireAccess()
        let provider = EventKitCalendarProvider(store: store)
        let title = "FocusFlow all-day \(UUID().uuidString)"
        let day = Calendar.current.startOfDay(for: Date().addingTimeInterval(12 * 86_400))

        let event = EKEvent(eventStore: store)
        event.title = title
        event.isAllDay = true
        event.startDate = day
        event.endDate = day
        event.calendar = calendar
        try save(event)
        defer { try? store.remove(event, span: .thisEvent, commit: true) }

        let nextDay = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: day))
        let found = try await provider.fetchEvents(in: DateInterval(start: day, end: nextDay)).first { $0.title == title }

        let mapped = try XCTUnwrap(found)
        XCTAssertTrue(mapped.isAllDay)
        XCTAssertEqual(mapped.startAt, day)
        XCTAssertEqual(mapped.endAt, nextDay, "Normalized to the end of the day, whatever EventKit reports")
    }

    func testARecurringEventComesBackAsSeparateOccurrences() async throws {
        let calendar = try requireAccess()
        let provider = EventKitCalendarProvider(store: store)
        let title = "FocusFlow recurring \(UUID().uuidString)"
        let start = Calendar.current.startOfDay(for: Date().addingTimeInterval(20 * 86_400)).addingTimeInterval(9 * 3_600)

        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = start.addingTimeInterval(1_800)
        event.calendar = calendar
        event.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: EKRecurrenceEnd(occurrenceCount: 3)))
        try save(event, span: .futureEvents)
        defer { try? store.remove(event, span: .futureEvents, commit: true) }

        let events = try await provider.fetchEvents(
            in: DateInterval(start: start.addingTimeInterval(-3_600), end: start.addingTimeInterval(4 * 86_400))
        ).filter { $0.title == title }

        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(Set(events.map(\.id)).count, 3, "Each occurrence needs its own ID")
    }

    func testReadingWithoutAccessThrows() async throws {
        guard EKEventStore.authorizationStatus(for: .event) != .fullAccess else {
            throw XCTSkip("Calendar access is granted, so the no-access path can't be exercised here.")
        }
        let provider = EventKitCalendarProvider(store: store)

        do {
            _ = try await provider.fetchEvents(in: DateInterval(start: Date(), end: Date().addingTimeInterval(3_600)))
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CalendarError, .accessDenied)
        }
    }
}
