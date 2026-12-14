import Foundation
import EventKit

/// Reads the calendars on this device through EventKit (iOS 17 full-access
/// read). Read-only: nothing here writes to the user's calendars, so only the
/// read permission is requested.
final class EventKitCalendarProvider: CalendarProvider {

    let kind: CalendarProviderKind = .apple

    private let store: EKEventStore

    /// - Parameter store: Reuse one store; Apple recommends a long-lived instance.
    init(store: EKEventStore = EKEventStore()) {
        self.store = store
    }

    // MARK: - Access

    func currentAccess() async -> CalendarAccess {
        Self.access(for: EKEventStore.authorizationStatus(for: .event))
    }

    func requestAccess() async throws -> Bool {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            return true
        case .denied, .restricted:
            // The system won't ask again; the user has to change it in Settings.
            return false
        default:
            return try await store.requestFullAccessToEvents()
        }
    }

    static func access(for status: EKAuthorizationStatus) -> CalendarAccess {
        switch status {
        case .notDetermined:
            return .notDetermined
        case .fullAccess:
            return .granted
        case .denied, .writeOnly:
            // Write-only access can add events but not read them.
            return .denied
        case .restricted:
            return .unavailable("Calendar access is restricted on this device, for example by Screen Time or a device profile.")
        @unknown default:
            return .denied
        }
    }

    // MARK: - Reading

    func fetchEvents(in interval: DateInterval) async throws -> [CalendarEvent] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            throw CalendarError.accessDenied
        }
        let store = self.store
        // The lookup is synchronous and can be slow with a big calendar, so keep
        // it off the main thread. The EventKit objects never leave that task:
        // only plain `CalendarEvent` values come back.
        return await Task.detached(priority: .userInitiated) {
            let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
            return store.events(matching: predicate).compactMap { Self.map($0) }
        }.value
    }

    // MARK: - Mapping

    private static func map(_ event: EKEvent) -> CalendarEvent? {
        // A cancelled meeting shouldn't take up room in the day.
        guard event.status != .canceled,
              let start = event.startDate,
              let end = event.endDate else { return nil }
        return makeEvent(from: EventValues(
            identifier: event.eventIdentifier ?? event.calendarItemIdentifier,
            title: event.title,
            start: start,
            end: end,
            isAllDay: event.isAllDay,
            calendarName: event.calendar?.title
        ))
    }

    /// The parts of an `EKEvent` the app uses, as plain values.
    struct EventValues {
        var identifier: String
        var title: String?
        var start: Date
        var end: Date
        var isAllDay: Bool
        var calendarName: String?
    }

    /// Builds the normalized event from plain values.
    ///
    /// - A recurring event reports the same identifier for every occurrence, so
    ///   the start time is added to keep each occurrence's ID unique.
    /// - EventKit ends an all-day event at 23:59:59 on its last day; that becomes
    ///   midnight at the end of the day (exclusive), matching `CalendarEvent`.
    static func makeEvent(from values: EventValues, calendar: Calendar = .current) -> CalendarEvent {
        let start = values.start
        let end = values.end
        let trimmed = values.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var startAt = start
        var endAt = end
        if values.isAllDay {
            startAt = calendar.startOfDay(for: start)
            let lastDay = calendar.startOfDay(for: max(end, start))
            // An end exactly at midnight is already exclusive; anything later in
            // the day means "through the end of that day".
            if end > lastDay || end <= startAt {
                endAt = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? end
            } else {
                endAt = end
            }
        }
        return CalendarEvent(
            id: "\(values.identifier)@\(Int(start.timeIntervalSince1970))",
            title: trimmed.isEmpty ? "(No title)" : trimmed,
            startAt: startAt,
            endAt: endAt,
            isAllDay: values.isAllDay,
            calendarName: values.calendarName
        )
    }
}
