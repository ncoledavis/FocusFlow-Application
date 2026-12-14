import Foundation

/// One interface over every calendar provider, with one of them selected as the
/// active source. Screens and view models talk to this and never to a specific
/// provider, so switching between demo, Apple and Google is a one-line change.
///
/// Only the active provider is read. Reading several at once would show an event
/// twice whenever a Google calendar is also synced into the Apple calendar.
///
/// Call it from the main actor.
final class CalendarService {

    private let providers: [CalendarProviderKind: CalendarProvider]
    private(set) var activeKind: CalendarProviderKind

    /// - Parameters:
    ///   - providers: The providers available. If two share a kind, the later one wins.
    ///   - activeKind: The provider to start with. Falls back to the first
    ///     available one if it isn't among `providers`.
    init(providers: [CalendarProvider], activeKind: CalendarProviderKind? = nil) {
        let byKind = Dictionary(providers.map { ($0.kind, $0) }, uniquingKeysWith: { _, later in later })
        self.providers = byKind
        if let activeKind, byKind[activeKind] != nil {
            self.activeKind = activeKind
        } else {
            self.activeKind = CalendarProviderKind.allCases.first { byKind[$0] != nil } ?? .demo
        }
    }

    /// The provider kinds this service can use, in display order.
    var availableKinds: [CalendarProviderKind] {
        CalendarProviderKind.allCases.filter { providers[$0] != nil }
    }

    var activeProvider: CalendarProvider? {
        providers[activeKind]
    }

    /// Makes `kind` the active provider. Returns false, changing nothing, if
    /// there's no provider of that kind.
    @discardableResult
    func select(_ kind: CalendarProviderKind) -> Bool {
        guard providers[kind] != nil else { return false }
        activeKind = kind
        return true
    }

    // MARK: - Reading

    func currentAccess() async -> CalendarAccess {
        guard let provider = activeProvider else { return .unavailable(CalendarError.noProvider.errorDescription ?? "") }
        return await provider.currentAccess()
    }

    func requestAccess() async throws -> Bool {
        guard let provider = activeProvider else { throw CalendarError.noProvider }
        return try await provider.requestAccess()
    }

    /// The active provider's events that overlap `interval`, cleaned up for
    /// display: anything outside the interval is dropped, repeated IDs are
    /// collapsed, and the result is in time order.
    func events(in interval: DateInterval) async throws -> [CalendarEvent] {
        guard let provider = activeProvider else { throw CalendarError.noProvider }
        let fetched = try await provider.fetchEvents(in: interval)
        return Self.normalized(fetched, in: interval)
    }

    /// Drops events outside `interval`, keeps the first of any events sharing an
    /// ID, and sorts by start time. At the same start, all-day events come first,
    /// then shorter-ending ones, then by title.
    static func normalized(_ events: [CalendarEvent], in interval: DateInterval) -> [CalendarEvent] {
        var seen = Set<String>()
        let unique = events.filter { event in
            event.overlaps(interval) && seen.insert(event.id).inserted
        }
        return unique.sorted { lhs, rhs in
            if lhs.startAt != rhs.startAt { return lhs.startAt < rhs.startAt }
            if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
            if lhs.endAt != rhs.endAt { return lhs.endAt < rhs.endAt }
            if lhs.title != rhs.title { return lhs.title < rhs.title }
            return lhs.id < rhs.id
        }
    }
}
