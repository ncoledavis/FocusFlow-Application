import UIKit
import GoogleSignIn
import FirebaseCore

/// `GoogleAuthorizing` backed by Google Sign-In. It reuses the OAuth client ID
/// that Firebase put in `GoogleService-Info.plist`.
@MainActor
final class GoogleSignInAuthorizer: GoogleAuthorizing {

    static let calendarScope = "https://www.googleapis.com/auth/calendar.readonly"

    private let clientID: String?
    private let registeredSchemes: [String]

    /// - Parameters:
    ///   - clientID: Defaults to the one from the Firebase plist, if there is one.
    ///   - registeredSchemes: The URL schemes in this app's Info.plist.
    init(
        clientID: String? = FirebaseApp.app()?.options.clientID,
        registeredSchemes: [String] = GoogleSignInAuthorizer.urlSchemesInInfoPlist()
    ) {
        self.clientID = clientID
        self.registeredSchemes = registeredSchemes
    }

    // MARK: - Setup checks

    var setupProblem: String? {
        Self.setupProblem(clientID: clientID, registeredSchemes: registeredSchemes)
    }

    /// Google Sign-In needs a client ID, and the app must be registered to receive
    /// the sign-in's callback URL. Without the URL scheme the SDK can raise an
    /// exception, so check for it up front and explain what's missing.
    static func setupProblem(clientID: String?, registeredSchemes: [String]) -> String? {
        guard let clientID, !clientID.isEmpty else {
            return "Google Calendar isn't set up yet. Turn on Google sign-in for your Firebase project, "
                + "download GoogleService-Info.plist again, and add it to the app (see the README, \"Google Calendar setup\")."
        }
        guard let reversed = reversedClientID(from: clientID),
              registeredSchemes.contains(reversed) else {
            return "Google sign-in can't return to the app yet. Set GOOGLE_REVERSED_CLIENT_ID in "
                + "Config/Local.xcconfig to the REVERSED_CLIENT_ID from GoogleService-Info.plist, then run "
                + "xcodegen generate (see the README, \"Google Calendar setup\")."
        }
        return nil
    }

    /// `123-abc.apps.googleusercontent.com` becomes `com.googleusercontent.apps.123-abc`.
    static func reversedClientID(from clientID: String) -> String? {
        let suffix = ".apps.googleusercontent.com"
        guard clientID.hasSuffix(suffix) else { return nil }
        let prefix = String(clientID.dropLast(suffix.count))
        return prefix.isEmpty ? nil : "com.googleusercontent.apps.\(prefix)"
    }

    nonisolated static func urlSchemesInInfoPlist() -> [String] {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    }

    // MARK: - GoogleAuthorizing

    func silentAccessToken() async -> String? {
        guard setupProblem == nil, configure() else { return nil }
        do {
            var user = GIDSignIn.sharedInstance.currentUser
            if user == nil, GIDSignIn.sharedInstance.hasPreviousSignIn() {
                user = try await GIDSignIn.sharedInstance.restorePreviousSignIn()
            }
            guard let user, user.grantedScopes?.contains(Self.calendarScope) == true else { return nil }
            return try await user.refreshTokensIfNeeded().accessToken.tokenString
        } catch {
            return nil
        }
    }

    func signIn() async throws -> String? {
        if let problem = setupProblem {
            throw CalendarError.notConfigured(problem)
        }
        guard configure(), let presenter = Self.topViewController() else {
            throw CalendarError.notSignedIn
        }
        do {
            let result = try await GIDSignIn.sharedInstance.signIn(
                withPresenting: presenter,
                hint: nil,
                additionalScopes: [Self.calendarScope]
            )
            // The user can untick the calendar permission on Google's consent screen.
            guard result.user.grantedScopes?.contains(Self.calendarScope) == true else { return nil }
            return try await result.user.refreshTokensIfNeeded().accessToken.tokenString
        } catch let error as GIDSignInError where error.code == .canceled {
            return nil
        }
    }

    /// Hands a URL the app was opened with to Google Sign-In. Returns whether it
    /// was a sign-in callback.
    static func handle(_ url: URL) -> Bool {
        GIDSignIn.sharedInstance.handle(url)
    }

    // MARK: - Helpers

    private func configure() -> Bool {
        guard let clientID else { return false }
        if GIDSignIn.sharedInstance.configuration?.clientID != clientID {
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        }
        return true
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
