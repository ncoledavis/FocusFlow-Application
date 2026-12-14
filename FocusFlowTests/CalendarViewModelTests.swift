import XCTest
@testable import FocusFlow

@MainActor
final class CalendarViewModelTests: XCTestCase {

    private let calendar = makeUTCCalendar()
    private let now = utcDate(2026, 11, 30, 14)   // a Monday afternoon
    private var suiteName = ""
    private var defaults = UserDefaults.standard

    override func setUp() {
        super.setUp()
        suiteName = "CalendarViewModelTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName) ?? .standard
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func makeViewModel(
        _ providers: [FakeCalendarProvider],
        activeKind: CalendarProviderKind? = nil
    ) -> CalendarViewModel {
        let service = CalendarService(providers: providers, activeKind: activeKind)
        return CalendarViewModel(service: service, defaults: defaults, calendar: calendar, now: { self.now })
    }

    private func provider(
        _ kind: CalendarProviderKind = .demo,
        access: CalendarAccess = .granted,
        events: [CalendarEvent] = []
    ) -> FakeCalendarProvider {
        let provider = FakeCalendarProvider(kind: kind)
        provider.access = access
        provider.events = events
        return provider
    }

    // MARK: - Starting out

    func testStartsOnTodayWithTheDayAsAMidnightToMidnightInterval() {
        let viewModel = makeViewModel([provider()])

        XCTAssertEqual(viewModel.selectedDay, utcDate(2026, 11, 30))
        XCTAssertEqual(viewModel.dayInterval, DateInterval(start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 1)))
        XCTAssertTrue(viewModel.isToday)
    }

    func testRestoresTheSourceChosenLastTime() {
        defaults.set("apple", forKey: CalendarViewModel.selectedProviderKey)

        let viewModel = makeViewModel([provider(.demo), provider(.apple)])

        XCTAssertEqual(viewModel.activeKind, .apple)
    }

    func testIgnoresAStoredSourceThatNoLongerExists() {
        defaults.set("outlook", forKey: CalendarViewModel.selectedProviderKey)
        let viewModel = makeViewModel([provider(.demo), provider(.apple)], activeKind: .demo)
        XCTAssertEqual(viewModel.activeKind, .demo)

        defaults.set("google", forKey: CalendarViewModel.selectedProviderKey)
        let missing = makeViewModel([provider(.demo)], activeKind: .demo)
        XCTAssertEqual(missing.activeKind, .demo, "Google isn't available here, so the selection is unchanged")
    }

    // MARK: - Loading

    func testLoadShowsTheDaysEvents() async {
        let events = [makeEvent("a", start: utcDate(2026, 11, 30, 9)), makeEvent("b", start: utcDate(2026, 11, 30, 11))]
        let fake = provider(events: events)
        let viewModel = makeViewModel([fake])

        await viewModel.load()

        XCTAssertEqual(viewModel.events.map(\.id), ["a", "b"])
        XCTAssertEqual(viewModel.access, .granted)
        XCTAssertFalse(viewModel.isLoading)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(fake.fetchedIntervals, [viewModel.dayInterval], "It asks for exactly that day")
    }

    func testLoadSplitsAllDayFromTimedEvents() async {
        let fake = provider(events: [
            makeEvent("timed", start: utcDate(2026, 11, 30, 9)),
            makeEvent("allday", start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 1), allDay: true)
        ])
        let viewModel = makeViewModel([fake])

        await viewModel.load()

        XCTAssertEqual(viewModel.allDayEvents.map(\.id), ["allday"])
        XCTAssertEqual(viewModel.timedEvents.map(\.id), ["timed"])
    }

    func testLoadDoesNotReadASourceThatHasNotBeenConnected() async {
        let fake = provider(.apple, access: .notDetermined, events: [makeEvent("a", start: utcDate(2026, 11, 30, 9))])
        let viewModel = makeViewModel([fake])

        await viewModel.load()

        XCTAssertEqual(viewModel.access, .notDetermined)
        XCTAssertTrue(viewModel.events.isEmpty)
        XCTAssertTrue(fake.fetchedIntervals.isEmpty)
        XCTAssertEqual(fake.requestCount, 0, "Loading never shows a permission prompt")
        XCTAssertFalse(viewModel.isLoading)
    }

    func testLoadReportsADeniedSource() async {
        let viewModel = makeViewModel([provider(.apple, access: .denied)])

        await viewModel.load()

        XCTAssertEqual(viewModel.access, .denied)
        XCTAssertTrue(viewModel.events.isEmpty)
    }

    func testLoadReportsAnUnavailableSourceAndWhy() async {
        let viewModel = makeViewModel([provider(.google, access: .unavailable("Set it up first."))])

        await viewModel.load()

        XCTAssertEqual(viewModel.access, .unavailable("Set it up first."))
        XCTAssertTrue(viewModel.events.isEmpty)
    }

    func testAFailedFetchShowsTheErrorAndClearsOnTheNextGoodLoad() async {
        let fake = provider(.apple, events: [makeEvent("a", start: utcDate(2026, 11, 30, 9))])
        fake.fetchError = CalendarError.network("offline")
        let viewModel = makeViewModel([fake])

        await viewModel.load()
        XCTAssertEqual(viewModel.errorMessage, CalendarError.network("offline").errorDescription)
        XCTAssertTrue(viewModel.events.isEmpty)

        fake.fetchError = nil
        await viewModel.load()
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.events.map(\.id), ["a"])
    }

    // MARK: - Connecting

    func testConnectingAsksForAccessThenShowsTheEvents() async {
        let fake = provider(.apple, access: .notDetermined, events: [makeEvent("a", start: utcDate(2026, 11, 30, 9))])
        let viewModel = makeViewModel([fake])
        await viewModel.load()
        XCTAssertTrue(viewModel.events.isEmpty)

        await viewModel.connect()

        XCTAssertEqual(fake.requestCount, 1)
        XCTAssertEqual(viewModel.access, .granted)
        XCTAssertEqual(viewModel.events.map(\.id), ["a"])
    }

    func testConnectingWhenThePersonSaysNoLeavesItDenied() async {
        let fake = provider(.apple, access: .notDetermined)
        fake.requestResult = .success(false)
        fake.grantsOnRequest = false
        let viewModel = makeViewModel([fake])

        await viewModel.connect()

        XCTAssertEqual(fake.requestCount, 1)
        XCTAssertNotEqual(viewModel.access, .granted)
        XCTAssertTrue(viewModel.events.isEmpty)
    }

    func testConnectingKeepsTheErrorWhenTheRequestFails() async {
        let fake = provider(.google, access: .notDetermined)
        fake.requestResult = .failure(CalendarError.notConfigured("Needs setup."))
        let viewModel = makeViewModel([fake])

        await viewModel.connect()

        XCTAssertEqual(viewModel.errorMessage, "Needs setup.")
    }

    // MARK: - Choosing a source

    func testSelectingASourceSwitchesLoadsAndRemembersIt() async {
        let demo = provider(.demo, events: [makeEvent("demo", start: utcDate(2026, 11, 30, 9))])
        let apple = provider(.apple, events: [makeEvent("apple", start: utcDate(2026, 11, 30, 10))])
        let viewModel = makeViewModel([demo, apple], activeKind: .demo)
        await viewModel.load()
        XCTAssertEqual(viewModel.events.map(\.id), ["demo"])

        await viewModel.select(.apple)

        XCTAssertEqual(viewModel.activeKind, .apple)
        XCTAssertEqual(viewModel.events.map(\.id), ["apple"])
        XCTAssertEqual(defaults.string(forKey: CalendarViewModel.selectedProviderKey), "apple")
    }

    func testSelectingAnUnavailableSourceIsIgnored() async {
        let viewModel = makeViewModel([provider(.demo)], activeKind: .demo)

        await viewModel.select(.google)

        XCTAssertEqual(viewModel.activeKind, .demo)
        XCTAssertNil(defaults.string(forKey: CalendarViewModel.selectedProviderKey))
    }

    func testTheSourceMenuListsTheAvailableSources() {
        let viewModel = makeViewModel([provider(.apple), provider(.demo)])

        XCTAssertEqual(viewModel.availableKinds, [.demo, .apple])
    }

    // MARK: - Days

    func testMovingByDayLoadsThatDay() async {
        let fake = provider()
        let viewModel = makeViewModel([fake])
        await viewModel.load()

        await viewModel.moveDay(by: 1)

        XCTAssertEqual(viewModel.selectedDay, utcDate(2026, 12, 1))
        XCTAssertFalse(viewModel.isToday)
        XCTAssertEqual(fake.fetchedIntervals.last, DateInterval(start: utcDate(2026, 12, 1), end: utcDate(2026, 12, 2)))

        await viewModel.moveDay(by: -2)

        XCTAssertEqual(viewModel.selectedDay, utcDate(2026, 11, 29))
    }

    func testShowTodayComesBack() async {
        let viewModel = makeViewModel([provider()])
        await viewModel.moveDay(by: 5)

        await viewModel.showToday()

        XCTAssertEqual(viewModel.selectedDay, utcDate(2026, 11, 30))
        XCTAssertTrue(viewModel.isToday)
    }

    // MARK: - Out-of-order responses

    func testALateAnswerForAnEarlierDayIsDiscarded() async {
        let monday = DateInterval(start: utcDate(2026, 11, 30), end: utcDate(2026, 12, 1))
        let fake = provider()
        fake.eventsFor = { interval in
            [makeEvent(interval == monday ? "monday" : "tuesday", start: interval.start.addingTimeInterval(3_600))]
        }
        var held: [CheckedContinuation<Void, Never>] = []
        fake.gate = { interval in
            // Hold Monday's fetch open until the test lets it finish.
            if interval == monday {
                await withCheckedContinuation { held.append($0) }
            }
        }
        let viewModel = makeViewModel([fake])

        let slowLoad = Task { await viewModel.load() }
        var spins = 0
        while held.isEmpty && spins < 1_000 {
            await Task.yield()
            spins += 1
        }
        XCTAssertEqual(held.count, 1, "Monday's fetch should be waiting")

        await viewModel.moveDay(by: 1)               // Tuesday finishes first
        XCTAssertEqual(viewModel.events.map(\.id), ["tuesday"])

        held.removeFirst().resume()                  // Monday's answer arrives late
        await slowLoad.value

        XCTAssertEqual(viewModel.events.map(\.id), ["tuesday"], "The stale Monday result must not overwrite it")
        XCTAssertFalse(viewModel.isLoading)
    }

    func testClearErrorResetsTheMessage() async {
        let fake = provider()
        fake.fetchError = CalendarError.invalidResponse
        let viewModel = makeViewModel([fake])
        await viewModel.load()
        XCTAssertNotNil(viewModel.errorMessage)

        viewModel.clearError()

        XCTAssertNil(viewModel.errorMessage)
    }
}
