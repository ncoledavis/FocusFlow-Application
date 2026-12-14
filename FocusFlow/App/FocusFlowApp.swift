import SwiftUI

@main
struct FocusFlowApp: App {

    private let authService: AuthService
    private let taskRepository: TaskRepository
    private let linkRepository: LinkRepository
    private let notificationService: NotificationService
    private let calendarService: CalendarService

    init() {
        FirebaseConfig.configureIfAvailable()
        // Use the live Firebase backend when configured; otherwise fall back to
        // in-memory mocks so the app still builds and runs end-to-end before
        // GoogleService-Info.plist is added.
        if FirebaseConfig.isConfigured {
            authService = FirebaseAuthService()
            taskRepository = FirestoreTaskRepository()
            linkRepository = FirestoreLinkRepository()
        } else {
            authService = MockAuthService()
            taskRepository = MockTaskRepository()
            linkRepository = MockLinkRepository()
        }
        // Local notifications don't depend on Firebase.
        notificationService = UserNotificationService()
        // The demo calendar is the default, so the Calendar tab works with no
        // permissions. Apple and Google are chosen from the tab's source menu.
        calendarService = CalendarService(
            providers: [
                MockCalendarProvider(),
                EventKitCalendarProvider(),
                GoogleCalendarProvider(auth: GoogleSignInAuthorizer())
            ],
            activeKind: .demo
        )
    }

    var body: some Scene {
        WindowGroup {
            RootView(
                authService: authService,
                taskRepository: taskRepository,
                linkRepository: linkRepository,
                notificationService: notificationService,
                calendarService: calendarService
            )
            .onOpenURL { url in
                // Google Sign-In returns to the app through a custom URL.
                _ = GoogleSignInAuthorizer.handle(url)
            }
        }
    }
}
