import AuthenticationServices
import Foundation
import UIKit
import VibeTransport

/// Native iOS authentication bridge:
/// - **Sign in with Apple**: native `ASAuthorizationController` (retained strongly across the flow).
/// - **Google / GitHub OAuth 2.0 + Double PKCE**: opens the pre-minted provider authorize URL directly in
///   `ASWebAuthenticationSession` while concurrently racing:
///   1. `ASWebAuthenticationSession` custom-scheme callback (`ninevibe://auth/callback`),
///   2. OS `.onOpenURL` deep-link delivery (when 2FA / external Safari bounces back to `9Vibe`),
///   3. PKCE-verified backend status polling (`POST /api/auth/oauth/poll`) so even if multi-step password + 2FA
///      stays on a browser page (or the user taps Cancel/Done after finishing login), 9Vibe dismisses the sheet
///      and completes sign-in automatically.
@MainActor
final class IOSAuthCoordinator: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding, ASWebAuthenticationPresentationContextProviding {

    static let shared = IOSAuthCoordinator()

    struct AppleCredentialResult {
        let identityToken: String
        let displayName: String?
    }

    private var appleContinuation: CheckedContinuation<AppleCredentialResult, Error>?
    private var activeAppleController: ASAuthorizationController?
    private var activeWebSession: ASWebAuthenticationSession?
    private var urlSchemeContinuation: CheckedContinuation<URL, Error>?
    private var urlSchemeExpectedState: String?
    private var activeOAuthTask: Task<URL, Error>?

    func performAppleSignIn(nonce: AuthAppleNonce) async throws -> AppleCredentialResult {
        if let prior = appleContinuation {
            appleContinuation = nil
            activeAppleController = nil
            prior.resume(throwing: AuthError.cancelled)
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.appleContinuation = continuation
            let provider = ASAuthorizationAppleIDProvider()
            let request = provider.createRequest()
            request.requestedScopes = [.fullName, .email]
            request.nonce = nonce.sha256Hex

            let controller = ASAuthorizationController(authorizationRequests: [request])
            controller.delegate = self
            controller.presentationContextProvider = self
            self.activeAppleController = controller
            controller.performRequests()
        }
    }

    func performWebOAuthWithPolling(
        url: URL,
        pkce: AuthPKCE,
        authManager: AuthManager,
        callbackScheme: String = "ninevibe"
    ) async throws -> URL {
        cancelActiveWebOAuth()

        let task = Task<URL, Error> { @MainActor in
            defer {
                self.activeWebSession?.cancel()
                self.activeWebSession = nil
                self.clearURLSchemeWaiter()
            }

            return try await withThrowingTaskGroup(of: URL.self) { group in
                // Channel 1: Native ASWebAuthenticationSession
                group.addTask { @MainActor in
                    try await self.runWebAuthSession(url: url, callbackScheme: callbackScheme)
                }
                // Channel 2: App-level `.onOpenURL` fallback (external Safari / 2FA app switch)
                group.addTask { @MainActor in
                    try await self.waitForURLSchemeCallback(expectedState: pkce.state)
                }
                // Channel 3: PKCE-verified backend status polling (auto-dismisses stuck browser sheet on completion)
                group.addTask { @MainActor in
                    try await authManager.waitForOAuthPoll(pkce: pkce, timeoutSeconds: 900)
                }

                defer {
                    group.cancelAll()
                    Task { @MainActor in
                        self.activeWebSession?.cancel()
                        self.activeWebSession = nil
                        self.clearURLSchemeWaiter()
                    }
                }

                var lastError: Error?
                while let result = await group.nextResult() {
                    switch result {
                    case .success(let callbackURL):
                        return callbackURL
                    case .failure(AuthError.cancelled):
                        // If the user tapped Cancel/Done on the browser sheet AFTER finishing web login,
                        // check the backend once before treating it as cancelled!
                        if let recovered = try? await self.recoverCompletedOAuthViaPoll(pkce: pkce, authManager: authManager) {
                            return recovered
                        }
                        throw AuthError.cancelled
                    case .failure(let err):
                        lastError = err
                        if case AuthError.unauthorized = err {
                            throw err
                        }
                    }
                }
                throw lastError ?? AuthError.cancelled
            }
        }
        activeOAuthTask = task
        defer {
            if activeOAuthTask == task { activeOAuthTask = nil }
        }
        return try await task.value
    }

    /// Delivers a `ninevibe://auth/callback?...` URL received by `VibeApp.onOpenURL`.
    /// Returns `true` if an active `performWebOAuthWithPolling` session consumed it.
    @discardableResult
    func deliverCallbackURL(_ url: URL) -> Bool {
        guard let expected = urlSchemeExpectedState, let cont = urlSchemeContinuation else {
            return false
        }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let gotState = comps?.queryItems?.first(where: { $0.name == "state" })?.value
        guard gotState == expected else { return false }
        urlSchemeContinuation = nil
        urlSchemeExpectedState = nil
        cont.resume(returning: url)
        return true
    }

    func cancelActiveWebOAuth() {
        activeOAuthTask?.cancel()
        activeOAuthTask = nil
        activeWebSession?.cancel()
        activeWebSession = nil
        clearURLSchemeWaiter()
    }

    private func recoverCompletedOAuthViaPoll(pkce: AuthPKCE, authManager: AuthManager) async throws -> URL? {
        let res = try await authManager.client.pollOAuthStatus(clientState: pkce.state, codeVerifier: pkce.codeVerifier)
        if res.status == "ready", let code = res.code, !code.isEmpty {
            var comps = URLComponents()
            comps.scheme = "ninevibe"
            comps.host = "auth"
            comps.path = "/callback"
            var items = [
                URLQueryItem(name: "code", value: code),
                URLQueryItem(name: "state", value: pkce.state),
            ]
            if let mode = res.mode { items.append(URLQueryItem(name: "mode", value: mode)) }
            if let provider = res.provider { items.append(URLQueryItem(name: "provider", value: provider)) }
            comps.queryItems = items
            return comps.url
        }
        return nil
    }

    private func runWebAuthSession(url: URL, callbackScheme: String) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { [weak self] callbackURL, error in
                    Task { @MainActor in
                        self?.activeWebSession = nil
                        if let callbackURL {
                            continuation.resume(returning: callbackURL)
                        } else if let authErr = error as? ASWebAuthenticationSessionError, authErr.code == .canceledLogin {
                            continuation.resume(throwing: AuthError.cancelled)
                        } else {
                            continuation.resume(throwing: AuthError.unauthorized(error?.localizedDescription ?? String(appLocalized: "OAuth sign-in failed")))
                        }
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = false
                self.activeWebSession = session
                if !session.start() {
                    self.activeWebSession = nil
                    continuation.resume(throwing: AuthError.unauthorized(String(appLocalized: "Could not start system browser session")))
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.activeWebSession?.cancel()
                self.activeWebSession = nil
            }
        }
    }

    private func waitForURLSchemeCallback(expectedState: String) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.urlSchemeExpectedState = expectedState
                self.urlSchemeContinuation = continuation
            }
        } onCancel: {
            Task { @MainActor in self.clearURLSchemeWaiter() }
        }
    }

    private func clearURLSchemeWaiter() {
        if let cont = urlSchemeContinuation {
            urlSchemeContinuation = nil
            urlSchemeExpectedState = nil
            cont.resume(throwing: AuthError.cancelled)
        }
    }

    // MARK: ASAuthorizationControllerDelegate

    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        Task { @MainActor in
            self.activeAppleController = nil
            guard let continuation = self.appleContinuation else { return }
            self.appleContinuation = nil
            guard let cred = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = cred.identityToken,
                  let token = String(data: tokenData, encoding: .utf8), !token.isEmpty else {
                continuation.resume(throwing: AuthError.unauthorized(String(appLocalized: "Apple did not return an identity token")))
                return
            }
            var name: String?
            if let comps = cred.fullName {
                let formatted = PersonNameComponentsFormatter.localizedString(from: comps, style: .default)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !formatted.isEmpty { name = formatted }
            }
            continuation.resume(returning: AppleCredentialResult(identityToken: token, displayName: name))
        }
    }

    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: Error
    ) {
        Task { @MainActor in
            self.activeAppleController = nil
            guard let continuation = self.appleContinuation else { return }
            self.appleContinuation = nil
            if let asErr = error as? ASAuthorizationError, asErr.code == .canceled {
                continuation.resume(throwing: AuthError.cancelled)
            } else {
                continuation.resume(throwing: AuthError.unauthorized(error.localizedDescription))
            }
        }
    }

    // MARK: Presentation Anchor

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        Self.keyWindow()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        Self.keyWindow()
    }

    private static func keyWindow() -> UIWindow {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes where scene.activationState == .foregroundActive {
            if let key = scene.windows.first(where: \.isKeyWindow) { return key }
            if let first = scene.windows.first { return first }
        }
        return scenes.first?.windows.first ?? UIWindow()
    }
}

private extension ThrowingTaskGroup where Failure == Error {
    mutating func nextResult() async -> Result<ChildTaskResult, Error>? {
        do {
            guard let value = try await next() else { return nil }
            return .success(value)
        } catch {
            return .failure(error)
        }
    }
}
