import XCTest
@testable import FocusFlow

@MainActor
final class CalendarServiceTests: XCTestCase {

    private let day = DateInterval(start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 1))

    private func fake(_ kind: CalendarProviderKind, events: [CalendarEvent] = []) -> FakeCalendarProvider {
        let provider = FakeCalendarProvider(kind: kind)
        provider.events = events
        return provider
    }

    // MARK: - Choosing a provider

    func testStartsOnTheRequestedProvider() {
        let service = CalendarService(providers: [fake(.demo), fake(.apple)], activeKind: .apple)

        XCTAssertEqual(service.activeKind, .apple)
        XCTAssertEqual(service.activeProvider?.kind, .apple)
    }

    func testFallsBackToTheFirstAvailableProviderIfTheRequestedOneIsMissing() {
        let service = CalendarService(providers: [fake(.apple), fake(.google)], activeKind: .demo)

        XCTAssertEqual(service.activeKind, .apple)
    }

    func testAvailableKindsFollowTheDisplayOrderNotTheInputOrder() {
        let service = CalendarService(providers: [fake(.google), fake(.demo), fake(.apple)])

        XCTAssertEqual(service.availableKinds, [.demo, .apple, .google])
    }

    func testSelectingAProviderSwitchesTheActiveOne() {
        let service = CalendarService(providers: [fake(.demo), fake(.apple)], activeKind: .demo)

        XCTAssertTrue(service.select(.apple))

        XCTAssertEqual(service.activeKind, .apple)
    }

    func testSelectingAMissingProviderChangesNothing() {
        let service = CalendarService(providers: [fake(.demo)], activeKind: .demo)

        XCTAssertFalse(service.select(.google))

        XCTAssertEqual(service.activeKind, .demo)
    }

    func testTheLaterProviderWinsWhenTwoShareAKind() async throws {
        let first = fake(.demo, events: [makeEvent("first", start: utcDate(2026, 11, 30, 9))])
        let second = fake(.demo, events: [makeEvent("second", start: utcDate(2026, 11, 30, 9))])
        let service = CalendarService(providers: [first, second])

        let events = try await service.events(in: day)

        XCTAssertEqual(events.map(\.id), ["second"])
    }

    // MARK: - Reading

    func testOnlyTheActiveProviderIsRead() async throws {
        let demo = fake(.demo, events: [makeEvent("demo", start: utcDate(2026, 11, 30, 9))])
        let apple = fake(.apple, events: [makeEvent("apple", start: utcDate(2026, 11, 30, 10))])
        let service = CalendarService(providers: [demo, apple], activeKind: .apple)

        let events = try await service.events(in: day)

        XCTAssertEqual(events.map(\.id), ["apple"])
        XCTAssertTrue(demo.fetchedIntervals.isEmpty, "The inactive provider isn't touched")
        XCTAssertEqual(apple.fetchedIntervals, [day])
    }

    func testSwitchingProviderChangesWhatIsRead() async throws {
        let demo = fake(.demo, events: [makeEvent("demo", start: utcDate(2026, 11, 30, 9))])
        let apple = fake(.apple, events: [makeEvent("apple", start: utcDate(2026, 11, 30, 10))])
        let service = CalendarService(providers: [demo, apple], activeKind: .demo)
        let before = try await service.events(in: day)

        service.select(.apple)
        let after = try await service.events(in: day)

        XCTAssertEqual(before.map(\.id), ["demo"])
        XCTAssertEqual(after.map(\.id), ["apple"])
    }

    func testEventsAreSortedByStartTime() async throws {
        let provider = fake(.demo, events: [
            makeEvent("late", start: utcDate(2026, 11, 30, 15)),
            makeEvent("early", start: utcDate(2026, 11, 30, 8)),
            makeEvent("middle", start: utcDate(2026, 11, 30, 12))
        ])

        let events = try await CalendarService(providers: [provider]).events(in: day)

        XCTAssertEqual(events.map(\.id), ["early", "middle", "late"])
    }

    func testAllDayEventsComeFirstAndTiesBreakByEndThenTitle() async throws {
        let nine = utcDate(2026, 11, 30, 9)
        let provider = fake(.demo, events: [
            makeEvent("long", title: "Zeta", start: nine, end: utcDate(2026, 11, 30, 11)),
            makeEvent("short-b", title: "Beta", start: nine, end: utcDate(2026, 11, 30, 10)),
            makeEvent("short-a", title: "Alpha", start: nine, end: utcDate(2026, 11, 30, 10)),
            makeEvent("allday", title: "Holiday", start: nine, end: utcDate(2026, 12, 1), allDay: true)
        ])

        let events = try await CalendarService(providers: [provider]).events(in: day)

        XCTAssertEqual(events.map(\.id), ["allday", "short-a", "short-b", "long"])
    }

    func testEventsOutsideTheIntervalAreDropped() async throws {
        let provider = fake(.demo, events: [
            makeEvent("inside", start: utcDate(2026, 11, 30, 9)),
            makeEvent("before", start: utcDate(2026, 11, 29, 9)),
            makeEvent("after", start: utcDate(2026, 12, 1, 9)),
            makeEvent("straddles", start: utcDate(2026, 11, 29, 23), end: utcDate(2026, 11, 30, 1))
        ])

        let events = try await CalendarService(providers: [provider]).events(in: day)

        XCTAssertEqual(Set(events.map(\.id)), ["inside", "straddles"])
    }

    func testDuplicateIDsAreCollapsedKeepingTheFirst() async throws {
        let nine = utcDate(2026, 11, 30, 9)
        let provider = fake(.demo, events: [
            makeEvent("same", title: "First copy", start: nine),
            makeEvent("same", title: "Second copy", start: nine)
        ])

        let events = try await CalendarService(providers: [provider]).events(in: day)

        XCTAssertEqual(events.map(\.title), ["First copy"])
    }

    func testProviderErrorsReachTheCaller() async {
        let provider = fake(.apple)
        provider.fetchError = CalendarError.accessDenied
        let service = CalendarService(providers: [provider])

        do {
            _ = try await service.events(in: day)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CalendarError, .accessDenied)
        }
    }

    // MARK: - Access

    func testAccessComesFromTheActiveProvider() async {
        let demo = fake(.demo)
        let apple = fake(.apple)
        apple.access = .denied
        let service = CalendarService(providers: [demo, apple], activeKind: .apple)

        let access = await service.currentAccess()

        XCTAssertEqual(access, .denied)
    }

    func testRequestingAccessAsksTheActiveProviderOnly() async throws {
        let demo = fake(.demo)
        let apple = fake(.apple)
        apple.access = .notDetermined
        let service = CalendarService(providers: [demo, apple], activeKind: .apple)

        let granted = try await service.requestAccess()

        XCTAssertTrue(granted)
        XCTAssertEqual(apple.requestCount, 1)
        XCTAssertEqual(demo.requestCount, 0)
    }

    // MARK: - No providers

    func testWithNoProvidersEverythingExplainsWhy() async {
        let service = CalendarService(providers: [])

        XCTAssertNil(service.activeProvider)
        XCTAssertTrue(service.availableKinds.isEmpty)
        let access = await service.currentAccess()
        guard case .unavailable = access else { return XCTFail("Expected unavailable, got \(access)") }
        do {
            _ = try await service.events(in: day)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CalendarError, .noProvider)
        }
        do {
            _ = try await service.requestAccess()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? CalendarError, .noProvider)
        }
    }
}
