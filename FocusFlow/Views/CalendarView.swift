import SwiftUI

/// The Calendar tab: one day's events from the active source, with day
/// navigation and a source picker.
struct CalendarView: View {
    @ObservedObject var viewModel: CalendarViewModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            dayBar
            content
        }
        .navigationTitle("Calendar")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { sourceMenu }
        }
        .safeAreaInset(edge: .bottom) {
            if let message = viewModel.errorMessage {
                ErrorBanner(message: message, onDismiss: viewModel.clearError)
            }
        }
        .task { await viewModel.load() }
    }

    // MARK: - Day navigation

    private var dayBar: some View {
        HStack {
            Button {
                Task { await viewModel.moveDay(by: -1) }
            } label: {
                Image(systemName: "chevron.left")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Previous day")

            Spacer()

            VStack(spacing: 2) {
                Text(viewModel.selectedDay.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(.headline)
                if viewModel.isToday {
                    Text("Today")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("Back to today") {
                        Task { await viewModel.showToday() }
                    }
                    .font(.caption.weight(.semibold))
                }
            }

            Spacer()

            Button {
                Task { await viewModel.moveDay(by: 1) }
            } label: {
                Image(systemName: "chevron.right")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Next day")
        }
        .padding(.horizontal)
        .padding(.vertical, 4)
    }

    private var sourceMenu: some View {
        Menu {
            Picker("Calendar source", selection: Binding(
                get: { viewModel.activeKind },
                set: { kind in Task { await viewModel.select(kind) } }
            )) {
                ForEach(viewModel.availableKinds) { kind in
                    Text(kind.title).tag(kind)
                }
            }
        } label: {
            Label(viewModel.activeKind.title, systemImage: "calendar")
        }
        .accessibilityLabel("Calendar source: \(viewModel.activeKind.title)")
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && viewModel.events.isEmpty {
            Spacer()
            ProgressView("Loading events…")
            Spacer()
        } else {
            switch viewModel.access {
            case .granted:
                if viewModel.events.isEmpty {
                    ContentUnavailableView {
                        Label("No events", systemImage: "calendar")
                    } description: {
                        Text("Nothing is scheduled for this day.")
                    }
                } else {
                    eventList
                }
            case .notDetermined:
                connectPrompt
            case .denied:
                deniedPrompt
            case .unavailable(let message):
                ContentUnavailableView {
                    Label("\(viewModel.activeKind.title) isn't available", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                }
            }
        }
    }

    private var eventList: some View {
        List {
            if !viewModel.allDayEvents.isEmpty {
                Section("All day") {
                    ForEach(viewModel.allDayEvents) { event in
                        EventRow(event: event)
                    }
                }
            }
            if !viewModel.timedEvents.isEmpty {
                Section("Schedule") {
                    ForEach(viewModel.timedEvents) { event in
                        EventRow(event: event)
                    }
                }
            }
        }
        .refreshable { await viewModel.load() }
    }

    private var connectPrompt: some View {
        ContentUnavailableView {
            Label("Connect \(viewModel.activeKind.title)", systemImage: "calendar.badge.plus")
        } description: {
            Text("FocusFlow only reads your calendar, so your events can appear next to your tasks. It never changes it.")
        } actions: {
            Button("Connect") {
                Task { await viewModel.connect() }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private var deniedPrompt: some View {
        if viewModel.activeKind == .apple {
            ContentUnavailableView {
                Label("Calendar access is off", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text("Allow calendar access for FocusFlow in Settings to see your events here.")
            } actions: {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView {
                Label("\(viewModel.activeKind.title) isn't connected", systemImage: "calendar.badge.exclamationmark")
            } description: {
                Text("Sign in and allow FocusFlow to read your calendar to see your events here.")
            } actions: {
                Button("Try again") {
                    Task { await viewModel.connect() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// One event: when, what, and which calendar it's from.
private struct EventRow: View {
    let event: CalendarEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(event.title)
                .font(.headline)
            Text(timeText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let name = event.calendarName {
                Label(name, systemImage: "calendar")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var timeText: String {
        if event.isAllDay { return "All day" }
        let start = event.startAt.formatted(date: .omitted, time: .shortened)
        let end = event.endAt.formatted(date: .omitted, time: .shortened)
        return "\(start) – \(end)"
    }
}

#Preview("Demo") {
    NavigationStack {
        CalendarView(
            viewModel: CalendarViewModel(
                service: CalendarService(providers: [MockCalendarProvider()], activeKind: .demo),
                defaults: UserDefaults(suiteName: "preview") ?? .standard
            )
        )
    }
}
