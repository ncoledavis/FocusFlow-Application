import Foundation

/// A source of calendar events. Implemented by EventKit, Google, and Mock
/// adapters (Task 8). Read-only for now; designed so write operations can be
/// added later without changing how events are read.
protocol CalendarProvider {
    var kind: CalendarProviderKind { get }

    /// Human-facing provider name (e.g. "Apple Calendar", "Google Calendar").
    var displayName: String { get }

    /// Where access stands right now. Never shows a permission prompt.
    func currentAccess() async -> CalendarAccess

    /// Asks for read access, showing the system prompt or sign-in if needed.
    /// Returns whether access was granted. Throws if it can't be asked for at
    /// all (for example, the provider isn't set up).
    func requestAccess() async throws -> Bool

    /// Fetch events overlapping the given date interval.
    func fetchEvents(in interval: DateInterval) async throws -> [CalendarEvent]
}

extension CalendarProvider {
    var displayName: String { kind.title }
}
