import AppKit
import AuthenticationServices
import Foundation
import Network
import VibeTransport

/// Native macOS authentication bridge:
/// - **Sign in with Apple**: native `ASAuthorizationController` (retained cleanly across the flow).
/// - **Google / GitHub OAuth 2.0 + Double PKCE**: opens the pre-minted provider authorize URL directly as a **new tab
///   inside the user's already-open default browser window** (`NSWorkspace.shared.open`), and races **three**
///   independent completion channels concurrently:
///   1. Local `127.0.0.1` loopback HTTP listener (`LoopbackOAuthServer`),
///   2. Native `ninevibe://auth/callback` URL scheme (`AppDelegate.application(_:open:)`),
///   3. PKCE-verified backend status polling (`POST /api/auth/oauth/poll`).
///   Whichever delivers the callback first cancels the others, brings 9Vibe back to the foreground, and completes login.
@MainActor
final class MacAuthCoordinator: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {

    static let shared = MacAuthCoordinator()

    struct AppleCredentialResult {
        let identityToken: String
        let displayName: String?
    }

    private var appleContinuation: CheckedContinuation<AppleCredentialResult, Error>?
    private var activeAppleController: ASAuthorizationController?
    private var activeLoopbackServer: LoopbackOAuthServer?
    private var urlSchemeContinuation: CheckedContinuation<URL, Error>?
    private var urlSchemeExpectedState: String?
    private var activeOAuthTask: Task<(callbackURL: URL, pkce: AuthPKCE), Error>?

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

    /// Starts a local `127.0.0.1` callback listener, pre-mints the direct Google/GitHub authorize URL via `prepare`,
    /// opens it in a new tab of the user's running browser, and races loopback + `ninevibe://` + `/api/auth/oauth/poll`.
    func performBrowserOAuth(
        authManager: AuthManager,
        prepare: @escaping (_ redirectURI: String) async throws -> (url: URL, pkce: AuthPKCE)
    ) async throws -> (callbackURL: URL, pkce: AuthPKCE) {
        cancelActiveOAuth()

        let task = Task<(callbackURL: URL, pkce: AuthPKCE), Error> { @MainActor in
            let server = LoopbackOAuthServer()
            self.activeLoopbackServer = server
            defer {
                if self.activeLoopbackServer === server {
                    self.activeLoopbackServer = nil
                }
                server.stop()
                self.clearURLSchemeWaiter()
            }

            let port = try await server.start()
            let redirectURI = "http://127.0.0.1:\(port)/callback"
            let (authorizeURL, pkce) = try await prepare(redirectURI)

            let opened = NSWorkspace.shared.open(authorizeURL)
            guard opened else {
                throw AuthError.unauthorized(String(appLocalized: "Could not open your default browser to complete sign-in."))
            }

            let callbackURL = try await withThrowingTaskGroup(of: URL.self) { group in
                // Channel 1: Local 127.0.0.1 HTTP loopback
                group.addTask {
                    try await server.waitForCallback(expectedState: pkce.state, timeoutSeconds: 900)
                }
                // Channel 2: Native macOS `ninevibe://auth/callback` URL scheme (triggers automatic foreground switch)
                group.addTask { @MainActor in
                    try await self.waitForURLSchemeCallback(expectedState: pkce.state)
                }
                // Channel 3: PKCE-verified backend status polling (immune to local proxy / firewall / browser redirect blocks)
                group.addTask { @MainActor in
                    try await authManager.waitForOAuthPoll(pkce: pkce, timeoutSeconds: 900)
                }

                defer {
                    group.cancelAll()
                    server.stop()
                    Task { @MainActor in self.clearURLSchemeWaiter() }
                }

                var lastError: Error?
                while let result = await group.nextResult() {
                    switch result {
                    case .success(let url):
                        return url
                    case .failure(AuthError.cancelled):
                        // If the whole outer task was cancelled by user, propagate immediately.
                        if Task.isCancelled { throw AuthError.cancelled }
                        lastError = AuthError.cancelled
                    case .failure(let err):
                        // Keep waiting if one channel (e.g. loopback) failed while others are still alive;
                        // propagate auth/server errors immediately.
                        lastError = err
                        if case AuthError.unauthorized = err {
                            throw err
                        }
                    }
                }
                throw lastError ?? AuthError.cancelled
            }

            Self.bringAppToFront()
            return (callbackURL, pkce)
        }
        activeOAuthTask = task
        defer {
            if activeOAuthTask == task { activeOAuthTask = nil }
        }
        return try await task.value
    }

    /// Delivers a `ninevibe://auth/callback?...` URL received by `AppDelegate.application(_:open:)`.
    /// Returns `true` if an active `performBrowserOAuth` session consumed it.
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

    func cancelActiveOAuth() {
        activeOAuthTask?.cancel()
        activeOAuthTask = nil
        activeLoopbackServer?.cancel()
        activeLoopbackServer = nil
        clearURLSchemeWaiter()
    }

    static func bringAppToFront() {
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        NSApp.activate(ignoringOtherApps: true)
        if let w = frontWindow() {
            w.orderFrontRegardless()
            w.makeKeyAndOrderFront(nil)
        } else {
            WorkbenchWindow.show()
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
        Self.frontWindow() ?? NSWindow()
    }

    private static func frontWindow() -> NSWindow? {
        if let key = NSApp.keyWindow { return key }
        if let main = NSApp.mainWindow { return main }
        return NSApp.windows.first(where: \.isVisible)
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

// MARK: - Ephemeral 127.0.0.1 HTTP Loopback Callback Listener

/// Minimal, zero-dependency IPv4 loopback HTTP server built on Apple's `Network` framework.
/// All mutable state is serialized on `queue` so timeout, user cancellation, and HTTP callback never race.
private final class LoopbackOAuthServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "cc.9vibe.oauth-loopback")
    private var listener: NWListener?
    private var boundPort: UInt16 = 0
    private var startContinuation: CheckedContinuation<UInt16, Error>?
    private var callbackContinuation: CheckedContinuation<URL, Error>?
    private var bufferedCallbackURL: URL?
    private var expectedState: String?
    private var timeoutWorkItem: DispatchWorkItem?
    private var stopped = false

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: AuthError.cancelled)
                    return
                }
                guard !self.stopped else {
                    continuation.resume(throwing: AuthError.cancelled)
                    return
                }
                do {
                    let params = NWParameters.tcp
                    params.allowLocalEndpointReuse = true
                    params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
                    let listener = try NWListener(using: params)
                    self.listener = listener
                    self.startContinuation = continuation

                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self else { return }
                        switch state {
                        case .ready:
                            let port = listener.port?.rawValue ?? 0
                            self.boundPort = port
                            if let cont = self.startContinuation {
                                self.startContinuation = nil
                                if port >= 1024 {
                                    cont.resume(returning: port)
                                } else {
                                    cont.resume(throwing: AuthError.unauthorized(String(appLocalized: "Failed to bind local OAuth callback port")))
                                }
                            }
                        case .failed(let err):
                            if let cont = self.startContinuation {
                                self.startContinuation = nil
                                cont.resume(throwing: AuthError.unauthorized(String(appLocalized: "Local OAuth callback listener failed: \(err.localizedDescription)")))
                            }
                            self.finishCallback(.failure(AuthError.unauthorized(String(appLocalized: "Local OAuth callback listener failed"))))
                        case .cancelled:
                            if let cont = self.startContinuation {
                                self.startContinuation = nil
                                cont.resume(throwing: AuthError.cancelled)
                            }
                        default:
                            break
                        }
                    }

                    listener.newConnectionHandler = { [weak self] conn in
                        self?.handleConnection(conn)
                    }
                    listener.start(queue: self.queue)
                } catch {
                    continuation.resume(throwing: AuthError.unauthorized(String(appLocalized: "Failed to start local OAuth callback server: \(error.localizedDescription)")))
                }
            }
        }
    }

    func waitForCallback(expectedState: String, timeoutSeconds: TimeInterval = 900) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [weak self] in
                    guard let self else {
                        continuation.resume(throwing: AuthError.cancelled)
                        return
                    }
                    if self.stopped {
                        continuation.resume(throwing: AuthError.cancelled)
                        return
                    }
                    self.expectedState = expectedState
                    if let buffered = self.bufferedCallbackURL {
                        self.bufferedCallbackURL = nil
                        continuation.resume(returning: buffered)
                        return
                    }
                    self.callbackContinuation = continuation
                    let timeout = DispatchWorkItem { [weak self] in
                        self?.finishCallback(.failure(AuthError.unauthorized(String(appLocalized: "Browser sign-in timed out. Please try again."))))
                    }
                    self.timeoutWorkItem = timeout
                    self.queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeout)
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.finishCallback(.failure(AuthError.cancelled))
            self?.tearDownLocked()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.tearDownLocked()
        }
    }

    private func tearDownLocked() {
        stopped = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        listener?.cancel()
        listener = nil
        if let cont = startContinuation {
            startContinuation = nil
            cont.resume(throwing: AuthError.cancelled)
        }
        if let cont = callbackContinuation {
            callbackContinuation = nil
            cont.resume(throwing: AuthError.cancelled)
        }
    }

    private func finishCallback(_ result: Result<URL, Error>) {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        if let cont = callbackContinuation {
            callbackContinuation = nil
            cont.resume(with: result)
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] content, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var acc = buffer
            if let content { acc.append(content) }

            let headerEnd = Data("\r\n\r\n".utf8)
            if acc.range(of: headerEnd) != nil || isComplete || error != nil || acc.count >= 16_384 {
                self.processHTTPRequest(acc, on: connection)
            } else {
                self.receiveHTTPRequest(on: connection, buffer: acc)
            }
        }
    }

    private func processHTTPRequest(_ rawData: Data, on connection: NWConnection) {
        guard let text = String(data: rawData, encoding: .utf8),
              let firstLine = text.split(separator: "\r\n", maxSplits: 1).first else {
            sendHTTP(on: connection, status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad request".utf8))
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" else {
            sendHTTP(on: connection, status: "405 Method Not Allowed", contentType: "text/plain; charset=utf-8", body: Data("Method not allowed".utf8))
            return
        }
        let target = String(parts[1])
        guard let url = URL(string: "http://127.0.0.1:\(boundPort)\(target)") else {
            sendHTTP(on: connection, status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Invalid URL".utf8))
            return
        }

        // Ignore browser auxiliary requests like /favicon.ico without interrupting the auth flow.
        guard url.path == "/callback" else {
            sendHTTP(on: connection, status: "204 No Content", contentType: "text/plain; charset=utf-8", body: Data())
            return
        }

        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = Dictionary((comps?.queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { _, last in last })
        if let expected = expectedState, let got = query["state"], got != expected {
            sendHTTP(on: connection, status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("This response does not belong to the active sign-in.".utf8))
            return
        }

        sendHTTP(on: connection, status: "204 No Content", contentType: "text/plain; charset=utf-8", body: Data()) { [weak self] in
            guard let self else { return }
            if self.callbackContinuation != nil {
                self.finishCallback(.success(url))
            } else {
                self.bufferedCallbackURL = url
            }
        }
    }

    private func sendHTTP(
        on connection: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        afterSend: (() -> Void)? = nil
    ) {
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Access-Control-Allow-Origin: *",
            "Cache-Control: no-store",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
            afterSend?()
        })
    }
}
