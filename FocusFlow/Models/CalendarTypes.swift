import Foundation

/// The calendar sources the app can read from.
enum CalendarProviderKind: String, Codable, CaseIterable, Identifiable {
    /// Sample events, for the demo and for running without permissions.
    case demo
    /// The calendars on this device, through EventKit.
    case apple
    /// Google Calendar, through Google Sign-In and the Calendar API.
    case google

    var id: String { rawValue }

    var title: String {
        switch self {
        case .demo: return "Demo"
        case .apple: return "Apple Calendar"
        case .google: return "Google Calendar"
        }
    }
}

/// Whether the app can read a provider's events right now.
enum CalendarAccess: Equatable {
    /// Not asked yet (or, for Google, not signed in).
    case notDetermined
    case granted
    /// The user said no, or turned it off in Settings.
    case denied
    /// Can't be used on this device or in this build. The message says why and,
    /// where possible, what to do about it.
    case unavailable(String)
}

/// Why reading a calendar failed.
enum CalendarError: LocalizedError, Equatable {
    case noProvider
    case accessDenied
    case notSignedIn
    case notConfigured(String)
    case network(String)
    case server(status: Int, message: String?)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .noProvider:
            return "No calendar is selected."
        case .accessDenied:
            return "FocusFlow doesn't have permission to read this calendar."
        case .notSignedIn:
            return "You're not signed in to this calendar. Connect it and try again."
        case .notConfigured(let message):
            return message
        case .network(let message):
            return "Couldn't reach the calendar: \(message)"
        case .server(let status, let message):
            if let message, !message.isEmpty {
                return "The calendar service returned an error (\(status)): \(message)"
            }
            return "The calendar service returned an error (\(status))."
        case .invalidResponse:
            return "The calendar service sent a response FocusFlow couldn't read."
        }
    }
}
