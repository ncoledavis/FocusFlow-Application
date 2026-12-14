import Foundation

/// A calendar with believable sample events, for the demo and for running
/// without any permissions. The events repeat by weekday, so every day around
/// today has something to show and the screen always looks lived-in.
final class MockCalendarProvider: CalendarProvider {

    let kind: CalendarProviderKind = .demo

    private let calendar: Calendar

    /// Past this many days from the requested start, nothing more is generated.
    private let maxDays = 400

    init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    func currentAccess() async -> CalendarAccess { .granted }

    func requestAccess() async throws -> Bool { true }

    func fetchEvents(in interval: DateInterval) async throws -> [CalendarEvent] {
        var events: [CalendarEvent] = []
        var day = calendar.startOfDay(for: interval.start)
        var count = 0
        while day < interval.end, count < maxDays {
            events.append(contentsOf: Self.events(on: day, calendar: calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
            count += 1
        }
        return events.filter { $0.overlaps(interval) }
    }

    // MARK: - Sample data

    private struct Template {
        let title: String
        let calendarName: String
        let startHour: Int
        let startMinute: Int
        let durationMinutes: Int
    }

    /// The sample events for one day, chosen by weekday.
    static func events(on day: Date, calendar: Calendar) -> [CalendarEvent] {
        let startOfDay = calendar.startOfDay(for: day)
        let weekday = calendar.component(.weekday, from: startOfDay)   // 1 = Sunday
        let isWeekday = (2...6).contains(weekday)

        var templates: [Template] = []
        if isWeekday {
            templates.append(Template(
                title: "Team standup", calendarName: "Work", startHour: 9, startMinute: 0, durationMinutes: 30
            ))
            templates.append(Template(
                title: "Lunch", calendarName: "Personal", startHour: 12, startMinute: 30, durationMinutes: 45
            ))
        }
        switch weekday {
        case 1:
            templates.append(Template(
                title: "Plan the week", calendarName: "Personal", startHour: 18, startMinute: 0, durationMinutes: 60
            ))
        case 3, 5:
            templates.append(Template(
                title: "Lecture: Algorithms", calendarName: "School", startHour: 14, startMinute: 0, durationMinutes: 90
            ))
        case 4:
            templates.append(Template(
                title: "Advisor meeting", calendarName: "School", startHour: 16, startMinute: 0, durationMinutes: 60
            ))
        case 7:
            templates.append(Template(
                title: "Gym", calendarName: "Personal", startHour: 10, startMinute: 0, durationMinutes: 60
            ))
        default:
            break
        }

        var events = templates.compactMap { template -> CalendarEvent? in
            guard let start = calendar.date(
                bySettingHour: template.startHour, minute: template.startMinute, second: 0, of: startOfDay
            ) else { return nil }
            return CalendarEvent(
                id: identifier(for: startOfDay, calendar: calendar, slug: template.title),
                title: template.title,
                startAt: start,
                endAt: start.addingTimeInterval(TimeInterval(template.durationMinutes * 60)),
                calendarName: template.calendarName
            )
        }

        if weekday == 6, let nextDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) {
            events.append(CalendarEvent(
                id: identifier(for: startOfDay, calendar: calendar, slug: "Project milestone due"),
                title: "Project milestone due",
                startAt: startOfDay,
                endAt: nextDay,
                isAllDay: true,
                calendarName: "School"
            ))
        }
        return events
    }

    private static func identifier(for startOfDay: Date, calendar: Calendar, slug: String) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: startOfDay)
        let stamp = (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
        return "demo-\(stamp)-\(slug.lowercased().replacingOccurrences(of: " ", with: "-"))"
    }
}
