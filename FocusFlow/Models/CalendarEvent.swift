import Foundation

/// A calendar event, normalized across providers (EventKit, Google, Mock).
/// The shared shape that the UI and timeline logic consume.
///
/// Times are absolute `Date`s. For an all-day event, `startAt` is midnight at
/// the start of its first day and `endAt` is midnight at the *end* of its last
/// day (exclusive), so a one-day event on the 30th runs from the 30th at 00:00 to
/// the 1st at 00:00. Every provider normalizes to this.
struct CalendarEvent: Codable, Identifiable, Equatable {
    /// Unique per occurrence: a recurring event's occurrences each get their own ID.
    var id: String
    var title: String
    var startAt: Date
    var endAt: Date
    var isAllDay: Bool

    /// Provider-defined calendar/source name, for display or filtering.
    var calendarName: String?

    init(
        id: String,
        title: String,
        startAt: Date,
        endAt: Date,
        isAllDay: Bool = false,
        calendarName: String? = nil
    ) {
        self.id = id
        self.title = title
        self.startAt = startAt
        self.endAt = endAt
        self.isAllDay = isAllDay
        self.calendarName = calendarName
    }

    /// Whether any part of the event falls inside `interval`. The end of the
    /// interval is exclusive, and an event that merely touches the interval's
    /// start or end doesn't count. A zero-length event counts if it starts
    /// inside the interval.
    func overlaps(_ interval: DateInterval) -> Bool {
        if endAt <= startAt {
            return startAt >= interval.start && startAt < interval.end
        }
        return startAt < interval.end && endAt > interval.start
    }
}
