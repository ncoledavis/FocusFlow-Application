import Foundation

/// Drives the Calendar screen: which day is showing, which source is active,
/// whether it can be read, and that day's events.
@MainActor
final class CalendarViewModel: ObservableObject {

    /// Where the chosen source is remembered between launches.
    static let selectedProviderKey = "calendar.selectedProvider"

    @Published private(set) var selectedDay: Date
    @Published private(set) var events: [CalendarEvent] = []
    @Published private(set) var access: CalendarAccess = .notDetermined
    @Published private(set) var isLoading = false
    @Published private(set) var activeKind: CalendarProviderKind
    @Published var errorMessage: String?

    private let service: CalendarService
    private let defaults: UserDefaults
    private let calendar: Calendar
    private let now: () -> Date

    /// Bumped by every load. A load that finds it has changed discards its
    /// result, so flipping days or sources quickly can't show stale events.
    private var loadGeneration = 0

    init(
        service: CalendarService,
        defaults: UserDefaults = .standard,
        calendar: Calendar = .current,
        now: @escaping () -> Date = Date.init
    ) {
        self.service = service
        self.defaults = defaults
        self.calendar = calendar
        self.now = now

        if let stored = defaults.string(forKey: Self.selectedProviderKey),
           let kind = CalendarProviderKind(rawValue: stored) {
            service.select(kind)
        }
        activeKind = service.activeKind
        selectedDay = calendar.startOfDay(for: now())
    }

    // MARK: - Derived

    var availableKinds: [CalendarProviderKind] {
        service.availableKinds
    }

    var isToday: Bool {
        calendar.isDate(selectedDay, inSameDayAs: now())
    }

    /// The whole selected day, midnight to midnight.
    var dayInterval: DateInterval {
        let end = calendar.date(byAdding: .day, value: 1, to: selectedDay) ?? selectedDay.addingTimeInterval(86_400)
        return DateInterval(start: selectedDay, end: end)
    }

    var allDayEvents: [CalendarEvent] {
        events.filter(\.isAllDay)
    }

    var timedEvents: [CalendarEvent] {
        events.filter { !$0.isAllDay }
    }

    // MARK: - Loading

    /// Refreshes the access state and, if the source can be read, the day's
    /// events. Never shows a permission prompt; see `connect()`.
    func load() async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        let interval = dayInterval

        let currentAccess = await service.currentAccess()
        guard generation == loadGeneration else { return }
        access = currentAccess

        guard currentAccess == .granted else {
            events = []
            isLoading = false
            return
        }

        do {
            let fetched = try await service.events(in: interval)
            guard generation == loadGeneration else { return }
            events = fetched
        } catch is CancellationError {
            if generation == loadGeneration { isLoading = false }
            return
        } catch {
            guard generation == loadGeneration else { return }
            events = []
            errorMessage = Self.message(for: error)
        }
        isLoading = false
    }

    /// Asks the active source for access (the system prompt, or Google sign-in),
    /// then loads.
    func connect() async {
        var requestError: String?
        do {
            _ = try await service.requestAccess()
        } catch {
            requestError = Self.message(for: error)
        }
        await load()
        if let requestError, errorMessage == nil {
            errorMessage = requestError
        }
    }

    // MARK: - Choosing what to show

    func select(_ kind: CalendarProviderKind) async {
        guard service.select(kind) else { return }
        activeKind = kind
        defaults.set(kind.rawValue, forKey: Self.selectedProviderKey)
        events = []
        await load()
    }

    func moveDay(by days: Int) async {
        guard let day = calendar.date(byAdding: .day, value: days, to: selectedDay) else { return }
        selectedDay = day
        await load()
    }

    func showToday() async {
        selectedDay = calendar.startOfDay(for: now())
        await load()
    }

    func clearError() {
        errorMessage = nil
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
