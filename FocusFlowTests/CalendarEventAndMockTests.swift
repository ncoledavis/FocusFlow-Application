import XCTest
@testable import FocusFlow

final class CalendarEventTests: XCTestCase {

    private let day = DateInterval(start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 1))

    func testEventInsideTheIntervalOverlaps() {
        XCTAssertTrue(makeEvent("a", start: utcDate(2026, 11, 30, 9), end: utcDate(2026, 11, 30, 10)).overlaps(day))
    }

    func testEventStraddlingEitherEdgeOverlaps() {
        XCTAssertTrue(makeEvent("a", start: utcDate(2026, 11, 29, 23), end: utcDate(2026, 11, 30, 1)).overlaps(day))
        XCTAssertTrue(makeEvent("b", start: utcDate(2026, 11, 30, 23), end: utcDate(2026, 12, 1, 1)).overlaps(day))
    }

    func testEventThatOnlyTouchesTheEdgeDoesNotOverlap() {
        XCTAssertFalse(makeEvent("a", start: utcDate(2026, 11, 29, 23), end: utcDate(2026, 11, 30)).overlaps(day),
                       "Ends exactly when the day starts")
        XCTAssertFalse(makeEvent("b", start: utcDate(2026, 12, 1), end: utcDate(2026, 12, 1, 1)).overlaps(day),
                       "Starts exactly when the day ends")
    }

    func testEventOutsideTheIntervalDoesNotOverlap() {
        XCTAssertFalse(makeEvent("a", start: utcDate(2026, 11, 28, 9), end: utcDate(2026, 11, 28, 10)).overlaps(day))
    }

    func testEventSpanningTheWholeIntervalOverlaps() {
        XCTAssertTrue(makeEvent("a", start: utcDate(2026, 11, 29), end: utcDate(2026, 12, 2)).overlaps(day))
    }

    func testZeroLengthEventCountsIfItStartsInsideTheInterval() {
        let at = utcDate(2026, 11, 30, 12)
        XCTAssertTrue(makeEvent("a", start: at, end: at).overlaps(day))
        XCTAssertTrue(makeEvent("b", start: day.start, end: day.start).overlaps(day), "The start is inclusive")
        XCTAssertFalse(makeEvent("c", start: day.end, end: day.end).overlaps(day), "The end is exclusive")
    }

    func testAllDayEventOverlapsOnlyItsOwnDays() {
        let allDay = makeEvent("a", start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 1), allDay: true)

        XCTAssertTrue(allDay.overlaps(day))
        XCTAssertFalse(allDay.overlaps(DateInterval(start: utcDate(2026, 12, 1), end: utcDate(2026, 12, 2))))
    }
}

final class MockCalendarProviderTests: XCTestCase {

    private let calendar = makeUTCCalendar()

    private func provider() -> MockCalendarProvider {
        MockCalendarProvider(calendar: calendar)
    }

    private func titles(on date: Date) async throws -> [String] {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        let events = try await provider().fetchEvents(in: DateInterval(start: start, end: end))
        return events.sorted { $0.startAt < $1.startAt }.map(\.title)
    }

    func testIsAlwaysAllowedAndNeedsNoPermission() async throws {
        let access = await provider().currentAccess()
        let granted = try await provider().requestAccess()

        XCTAssertEqual(access, .granted)
        XCTAssertTrue(granted)
        XCTAssertEqual(provider().kind, .demo)
        XCTAssertEqual(provider().displayName, "Demo")
    }

    func testMondayHasAStandupAndLunch() async throws {
        let monday = utcDate(2026, 11, 30)
        let events = try await provider().fetchEvents(in: DateInterval(start: monday, end: utcDate(2026, 12, 1)))
        XCTAssertEqual(events.map(\.title).sorted(), ["Lunch", "Team standup"])

        let standup = try XCTUnwrap(events.first { $0.title == "Team standup" })
        XCTAssertEqual(standup.startAt, utcDate(2026, 11, 30, 9))
        XCTAssertEqual(standup.endAt, utcDate(2026, 11, 30, 9, 30))
        XCTAssertFalse(standup.isAllDay)
        XCTAssertEqual(standup.calendarName, "Work")
    }

    func testEachWeekdayHasItsOwnEvents() async throws {
        let tuesday = try await titles(on: utcDate(2026, 12, 1))
        let wednesday = try await titles(on: utcDate(2026, 12, 2))
        let thursday = try await titles(on: utcDate(2026, 12, 3))
        XCTAssertEqual(tuesday, ["Team standup", "Lunch", "Lecture: Algorithms"])
        XCTAssertEqual(wednesday, ["Team standup", "Lunch", "Advisor meeting"])
        XCTAssertEqual(thursday, tuesday)
    }

    func testFridayHasAnAllDayEventWithAnExclusiveEnd() async throws {
        let friday = utcDate(2026, 12, 4)
        let events = try await provider().fetchEvents(in: DateInterval(start: friday, end: utcDate(2026, 12, 5)))

        let milestone = try XCTUnwrap(events.first { $0.isAllDay })
        XCTAssertEqual(milestone.title, "Project milestone due")
        XCTAssertEqual(milestone.startAt, utcDate(2026, 12, 4))
        XCTAssertEqual(milestone.endAt, utcDate(2026, 12, 5))
    }

    func testWeekendsAreLighter() async throws {
        let saturday = try await titles(on: utcDate(2026, 12, 5))
        let sunday = try await titles(on: utcDate(2026, 12, 6))
        XCTAssertEqual(saturday, ["Gym"])
        XCTAssertEqual(sunday, ["Plan the week"])
    }

    func testOnlyEventsOverlappingTheIntervalAreReturned() async throws {
        let betweenMeetings = DateInterval(start: utcDate(2026, 11, 30, 10), end: utcDate(2026, 11, 30, 12))
        let between = try await provider().fetchEvents(in: betweenMeetings)
        XCTAssertTrue(between.isEmpty, "Between the standup and lunch")

        let duringStandup = DateInterval(start: utcDate(2026, 11, 30, 9, 15), end: utcDate(2026, 11, 30, 9, 20))
        let during = try await provider().fetchEvents(in: duringStandup)
        XCTAssertEqual(during.map(\.title), ["Team standup"])
    }

    func testAWeekSpansSeveralDaysAndEveryIDIsUnique() async throws {
        let week = DateInterval(start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 7))

        let events = try await provider().fetchEvents(in: week)

        XCTAssertEqual(Set(events.map(\.id)).count, events.count)
        XCTAssertGreaterThan(events.count, 10)
    }
}
