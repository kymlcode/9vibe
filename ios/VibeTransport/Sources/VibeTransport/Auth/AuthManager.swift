import Foundation
import Observation

/// Storage interface for persisting sensitive auth tokens (implemented via Keychain on iOS/macOS, in-memory in tests).
public protocol AuthSecretStorage: AnyObject {
    func get(_ account: String) throws -> String?
    func set(_ value: String, for account: String) throws
    func remove(_ account: String) throws
}

public final class InMemoryAuthSecretStorage: AuthSecretStorage {
    public private(set) var items: [String: String] = [:]
    public init() {}
    public func get(_ account: String) throws -> String? { items[account] }
    public func set(_ value: String, for account: String) throws { items[account] = value }
    public func remove(_ account: String) throws { items[account] = nil }
}

/// Shared cross-platform (`iOS` + `macOS`) user authentication and entitlement state coordinator.
/// Modeled on T3 Code's `cloudAccountService` lifecycle: single-flight token rotation, clean account-switch cleanup,
/// and CryptoKit offline verification of the Ed25519 `entitlementToken`.
@MainActor
@Observable
public final class AuthManager {
    public nonisolated static let defaultStorageAccount = "auth.session.v1"

    private struct StoredState: Codable, Equatable {
        var sessionId: String
        var accessToken: String
        var accessExpiresAt: Int64
        var refreshToken: String
        var user: AuthUser
        var identities: [AuthIdentity]
        var entitlement: AuthEntitlement
        var entitlementToken: String
        var entitlementPublicKey: String?
        var issuer: String?
        var hosts: [AuthLinkedHost]
    }

    public private(set) var user: AuthUser?
    public private(set) var identities: [AuthIdentity] = []
    public private(set) var entitlement: AuthEntitlement?
    public private(set) var entitlementToken: String?
    public private(set) var hosts: [AuthLinkedHost] = []
    public private(set) var sessions: [AuthDeviceSession] = []
    public private(set) var providersInfo: AuthProvidersInfo?
    public private(set) var isBusy = false
    public var lastError: String?

    public var isSignedIn: Bool { user != nil && refreshToken != nil }

    /// Ed25519 public key (raw 32-byte base64) used by the local Mac host to verify Cloud Connect mint proofs.
    public var effectiveCloudMintPublicKey: String? {
        providersInfo?.effectiveCloudMintPublicKey ?? entitlementPublicKey
    }

    /// Issuer URL used by the local Mac host to verify Cloud Connect mint proofs.
    public var effectiveIssuer: String? {
        providersInfo?.issuer ?? issuer
    }

    /// Persistent per-install Ed25519 identity used for Cloud Connect Proof-of-Possession redemption.
    public func cloudProofIdentity() -> CloudProofIdentity {
        if let cached = cachedCloudProofIdentity { return cached }
        let loaded = CloudProofIdentity.loadOrCreate(storage: storage)
        cachedCloudProofIdentity = loaded
        return loaded
    }

    /// Cryptographically verified offline entitlement claims (using the backend's Ed25519 public key).
    public var verifiedEntitlement: VerifiedEntitlementClaims? {
        guard let token = entitlementToken,
              let pub = entitlementPublicKey ?? providersInfo?.entitlementPublicKey,
              let uid = user?.id else { return nil }
        return EntitlementVerifier.verify(
            token: token,
            publicKeyBase64: pub,
            expectedIssuer: issuer ?? providersInfo?.issuer,
            expectedUserId: uid
        )
    }

    /// Invoked whenever the signed-in user changes (`nil -> user`, `userA -> userB`, or `user -> nil`).
    @ObservationIgnored public var onAccountChange: ((_ previousUserId: String?, _ newUserId: String?) -> Void)?

    @ObservationIgnored public let client: AuthClient
    @ObservationIgnored private let storage: AuthSecretStorage
    @ObservationIgnored private let storageAccount: String
    @ObservationIgnored private let deviceIdProvider: () -> String
    @ObservationIgnored private let platform: String
    @ObservationIgnored private let deviceNameProvider: () -> String?

    @ObservationIgnored private var sessionId: String?
    @ObservationIgnored private var accessToken: String?
    @ObservationIgnored private var accessExpiresAt: Int64 = 0
    @ObservationIgnored private var refreshToken: String?
    @ObservationIgnored private var entitlementPublicKey: String?
    @ObservationIgnored private var issuer: String?
    @ObservationIgnored private var cachedCloudProofIdentity: CloudProofIdentity?
    @ObservationIgnored private var refreshInFlight: Task<AuthSessionTokens, Error>?
    @ObservationIgnored private var completedOAuthStates: Set<String> = []
    @ObservationIgnored private var inFlightOAuthCompletions: [String: Task<Void, Error>] = [:]
    public private(set) var pendingOAuth: AuthPendingOAuth?

    public init(
        client: AuthClient,
        storage: AuthSecretStorage,
        storageAccount: String = AuthManager.defaultStorageAccount,
        deviceId: @escaping () -> String,
        platform: String,
        deviceName: @escaping () -> String? = { nil }
    ) {
        self.client = client
        self.storage = storage
        self.storageAccount = storageAccount
        self.deviceIdProvider = deviceId
        self.platform = platform
        self.deviceNameProvider = deviceName
        restorePersistedState()
    }

    // MARK: discovery & bootstrap

    public func loadProviders() async {
        do {
            let info = try await client.fetchProviders()
            providersInfo = info
            entitlementPublicKey = info.entitlementPublicKey
            issuer = info.issuer
            persistStateIfSignedIn()
        } catch {
            // Keep existing cached provider info if offline.
        }
    }

    /// Refreshes provider metadata and, if signed in, validates/refreshes the session and account snapshot.
    public func bootstrap() async {
        await loadProviders()
        if isSignedIn {
            try? await refreshProfile()
        }
    }

    // MARK: Email OTP

    @discardableResult
    public func startEmailOTP(email: String, linkToCurrentAccount: Bool = false) async throws -> EmailOTPStartResponse {
        lastError = nil
        let token = linkToCurrentAccount ? try await validAccessToken() : nil
        return try await client.startEmailOTP(
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            purpose: linkToCurrentAccount ? "link" : "login",
            accessToken: token
        )
    }

    public func verifyEmailOTP(email: String, code: String, linkToCurrentAccount: Bool = false) async throws {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if linkToCurrentAccount {
            let token = try await validAccessToken()
            let snap = try await client.linkEmailOTP(email: trimmedEmail, code: trimmedCode, accessToken: token)
            applySnapshot(snap)
        } else {
            let res = try await client.verifyEmailOTP(
                email: trimmedEmail,
                code: trimmedCode,
                deviceId: deviceIdProvider(),
                platform: platform,
                deviceName: deviceNameProvider()
            )
            applyAuthResponse(res)
        }
    }

    // MARK: Sign in with Apple

    public func completeAppleSignIn(
        identityToken: String,
        nonce: String,
        displayName: String?,
        linkToCurrentAccount: Bool = false
    ) async throws {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        if linkToCurrentAccount {
            let token = try await validAccessToken()
            let snap = try await client.linkApple(
                identityToken: identityToken,
                nonce: nonce,
                displayName: displayName,
                accessToken: token
            )
            applySnapshot(snap)
        } else {
            let res = try await client.signInWithApple(
                identityToken: identityToken,
                nonce: nonce,
                displayName: displayName,
                deviceId: deviceIdProvider(),
                platform: platform,
                deviceName: deviceNameProvider()
            )
            applyAuthResponse(res)
        }
    }

    // MARK: Google & GitHub OAuth 2.0 + Double PKCE

    /// Pre-mints the direct Google/GitHub OAuth authorize URL over JSON API before opening the browser.
    public func prepareOAuthLoginAsync(
        provider: AuthProviderKind,
        redirectURI: String = "ninevibe://auth/callback"
    ) async throws -> (url: URL, pkce: AuthPKCE) {
        let pkce = AuthPKCE.generate()
        let url = try await client.oauthStartURLAsync(
            provider: provider,
            pkce: pkce,
            redirectURI: redirectURI,
            deviceId: deviceIdProvider(),
            platform: platform,
            deviceName: deviceNameProvider()
        )
        pendingOAuth = AuthPendingOAuth(provider: provider, pkce: pkce, linkToCurrentAccount: false)
        return (url, pkce)
    }

    public func prepareOAuthLogin(
        provider: AuthProviderKind,
        redirectURI: String = "ninevibe://auth/callback"
    ) throws -> (url: URL, pkce: AuthPKCE) {
        let pkce = AuthPKCE.generate()
        guard let url = client.oauthStartURL(
            provider: provider,
            pkce: pkce,
            redirectURI: redirectURI,
            deviceId: deviceIdProvider(),
            platform: platform,
            deviceName: deviceNameProvider()
        ) else {
            throw AuthError.invalidInput("Unsupported OAuth provider")
        }
        pendingOAuth = AuthPendingOAuth(provider: provider, pkce: pkce, linkToCurrentAccount: false)
        return (url, pkce)
    }

    public func prepareOAuthLink(
        provider: AuthProviderKind,
        redirectURI: String = "ninevibe://auth/callback"
    ) async throws -> (url: URL, pkce: AuthPKCE) {
        let pkce = AuthPKCE.generate()
        let token = try await validAccessToken()
        let url = try await client.oauthLinkStartURL(
            provider: provider,
            pkce: pkce,
            redirectURI: redirectURI,
            deviceId: deviceIdProvider(),
            platform: platform,
            deviceName: deviceNameProvider(),
            accessToken: token
        )
        pendingOAuth = AuthPendingOAuth(provider: provider, pkce: pkce, linkToCurrentAccount: true)
        return (url, pkce)
    }

    public func clearPendingOAuth(state: String? = nil) {
        if let state {
            if pendingOAuth?.pkce.state == state { pendingOAuth = nil }
        } else {
            pendingOAuth = nil
        }
    }

    /// Handles an incoming `ninevibe://auth/callback?...` URL delivered via OS URL scheme (`onOpenURL` / `application(_:open:)`).
    /// Returns `true` if the URL matched and completed the pending OAuth flow.
    @discardableResult
    public func handleIncomingOAuthCallbackURL(_ url: URL) async throws -> Bool {
        guard url.scheme?.lowercased() == "ninevibe",
              url.host?.lowercased() == "auth",
              url.path == "/callback" || url.path.isEmpty else {
            return false
        }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let state = comps?.queryItems?.first(where: { $0.name == "state" })?.value
        if let state, completedOAuthStates.contains(state) {
            return true
        }
        guard let pending = pendingOAuth else { return false }
        if let state, state != pending.pkce.state { return false }
        try await completeOAuthCallback(url: url, pkce: pending.pkce, linkToCurrentAccount: pending.linkToCurrentAccount)
        return true
    }

    /// Polls `POST /api/auth/oauth/poll` once for the active `pendingOAuth` session (e.g. when returning to foreground).
    /// Returns `true` when the OAuth session completed cleanly.
    @discardableResult
    public func pollPendingOAuthOnce() async throws -> Bool {
        guard let pending = pendingOAuth else { return false }
        if completedOAuthStates.contains(pending.pkce.state) {
            pendingOAuth = nil
            return true
        }
        let res = try await client.pollOAuthStatus(clientState: pending.pkce.state, codeVerifier: pending.pkce.codeVerifier)
        switch res.status {
        case "ready":
            guard let code = res.code, !code.isEmpty else { return false }
            let url = Self.syntheticCallbackURL(code: code, state: pending.pkce.state, mode: res.mode, provider: res.provider)
            try await completeOAuthCallback(url: url, pkce: pending.pkce, linkToCurrentAccount: pending.linkToCurrentAccount)
            return true
        case "consumed":
            completedOAuthStates.insert(pending.pkce.state)
            pendingOAuth = nil
            try? await refreshProfile()
            return true
        case "error":
            pendingOAuth = nil
            let desc = (res.errorDescription ?? res.error ?? "Authentication failed").replacingOccurrences(of: "+", with: " ")
            if res.error == "access_denied" { throw AuthError.cancelled }
            throw AuthError.unauthorized(desc)
        case "expired":
            pendingOAuth = nil
            return false
        default:
            return false
        }
    }

    /// Polls `POST /api/auth/oauth/poll` until the backend callback records a ready exchange code, an error, or timeout.
    /// Designed to race alongside `ASWebAuthenticationSession` / local loopback server so browser password+2FA logins
    /// always return to the app even if the browser blocks or skips the custom-scheme / localhost redirect.
    public func waitForOAuthPoll(
        pkce: AuthPKCE,
        intervalNanoseconds: UInt64 = 1_200_000_000,
        timeoutSeconds: TimeInterval = 900
    ) async throws -> URL {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        // Small initial grace delay so the fast direct redirect/loopback path wins with zero extra network calls.
        try await Task.sleep(nanoseconds: 1_500_000_000)
        while !Task.isCancelled && Date() < deadline {
            if completedOAuthStates.contains(pkce.state) {
                throw AuthError.cancelled
            }
            if let res = try? await client.pollOAuthStatus(clientState: pkce.state, codeVerifier: pkce.codeVerifier) {
                switch res.status {
                case "ready":
                    if let code = res.code, !code.isEmpty {
                        return Self.syntheticCallbackURL(code: code, state: pkce.state, mode: res.mode, provider: res.provider)
                    }
                case "error":
                    let desc = (res.errorDescription ?? res.error ?? "Authentication failed").replacingOccurrences(of: "+", with: " ")
                    if res.error == "access_denied" { throw AuthError.cancelled }
                    throw AuthError.unauthorized(desc)
                case "expired":
                    throw AuthError.unauthorized("Sign-in session expired. Please try again.")
                case "consumed":
                    // Another delivery channel (loopback or URL scheme) already exchanged this code.
                    return Self.syntheticCallbackURL(code: "__consumed__", state: pkce.state, mode: res.mode, provider: res.provider)
                default:
                    break
                }
            }
            try await Task.sleep(nanoseconds: intervalNanoseconds)
        }
        throw Task.isCancelled ? AuthError.cancelled : AuthError.unauthorized("Sign-in timed out. Please try again.")
    }

    private static func syntheticCallbackURL(code: String, state: String, mode: String?, provider: String?) -> URL {
        var comps = URLComponents()
        comps.scheme = "ninevibe"
        comps.host = "auth"
        comps.path = "/callback"
        var items = [
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "state", value: state),
        ]
        if let mode { items.append(URLQueryItem(name: "mode", value: mode)) }
        if let provider { items.append(URLQueryItem(name: "provider", value: provider)) }
        comps.queryItems = items
        return comps.url ?? URL(string: "ninevibe://auth/callback")!
    }

    public func completeOAuthCallback(url: URL, pkce: AuthPKCE, linkToCurrentAccount: Bool = false) async throws {
        // Deduplicate concurrent delivery channels (loopback + ninevibe:// URL scheme + status poll) for the same state.
        if completedOAuthStates.contains(pkce.state) {
            clearPendingOAuth(state: pkce.state)
            return
        }
        if let existing = inFlightOAuthCompletions[pkce.state] {
            return try await existing.value
        }

        let task = Task<Void, Error> { @MainActor in
            isBusy = true
            lastError = nil
            defer { isBusy = false }

            guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw AuthError.invalidInput("Invalid OAuth callback URL")
            }
            let items = comps.queryItems ?? []
            let query = Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { _, last in last })

            guard query["state"] == pkce.state else {
                throw AuthError.unauthorized("OAuth state mismatch")
            }
            if let err = query["error"] {
                let desc = (query["error_description"] ?? err).replacingOccurrences(of: "+", with: " ")
                if err == "access_denied" { throw AuthError.cancelled }
                throw AuthError.unauthorized(desc)
            }
            guard let code = query["code"], !code.isEmpty else {
                throw AuthError.unauthorized("Missing authorization code")
            }
            if code == "__consumed__" {
                completedOAuthStates.insert(pkce.state)
                clearPendingOAuth(state: pkce.state)
                if isSignedIn { try? await refreshProfile() }
                return
            }

            if linkToCurrentAccount || query["mode"] == "link" {
                let snap = try await client.exchangeOAuthLinkCode(code: code, codeVerifier: pkce.codeVerifier)
                applySnapshot(snap)
            } else {
                let res = try await client.exchangeOAuthCode(
                    code: code,
                    codeVerifier: pkce.codeVerifier,
                    deviceId: deviceIdProvider(),
                    platform: platform,
                    deviceName: deviceNameProvider()
                )
                applyAuthResponse(res)
            }
            completedOAuthStates.insert(pkce.state)
            clearPendingOAuth(state: pkce.state)
        }
        inFlightOAuthCompletions[pkce.state] = task
        defer { inFlightOAuthCompletions[pkce.state] = nil }
        try await task.value
    }

    // MARK: Token refresh (single-flight) & authenticated calls

    public func validAccessToken() async throws -> String {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        // Refresh 60s before expiry so requests never race expiration.
        if let token = accessToken, accessExpiresAt > nowMs + 60_000 {
            return token
        }
        let rotated = try await refreshTokensSingleFlight()
        return rotated.accessToken
    }

    private func refreshTokensSingleFlight() async throws -> AuthSessionTokens {
        if let existing = refreshInFlight {
            return try await existing.value
        }
        guard let currentRefresh = refreshToken else {
            throw AuthError.unauthorized("Not signed in")
        }
        let clientRef = client
        let devName = deviceNameProvider()
        let task = Task<AuthSessionTokens, Error> {
            let res = try await clientRef.refresh(refreshToken: currentRefresh, deviceName: devName)
            await MainActor.run {
                self.applyAuthResponse(res)
            }
            return res.session
        }
        refreshInFlight = task
        defer { refreshInFlight = nil }
        do {
            return try await task.value
        } catch AuthError.unauthorized {
            clearLocalAccountState()
            throw AuthError.unauthorized("Session expired. Please sign in again.")
        }
    }

    private func withFreshToken<T>(_ op: (String) async throws -> T) async throws -> T {
        let token = try await validAccessToken()
        do {
            return try await op(token)
        } catch AuthError.unauthorized {
            let rotated = try await refreshTokensSingleFlight()
            return try await op(rotated.accessToken)
        }
    }

    // MARK: Account, Sessions, Identities & Host linking

    public func refreshProfile() async throws {
        let snap = try await withFreshToken { try await client.fetchMe(accessToken: $0) }
        applySnapshot(snap)
    }

    public func updateDisplayName(_ name: String) async throws {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        let snap = try await withFreshToken { try await client.updateDisplayName(name, accessToken: $0) }
        applySnapshot(snap)
    }

    public func refreshSessions() async throws {
        let list = try await withFreshToken { try await client.listSessions(accessToken: $0) }
        sessions = list
    }

    public func revokeSession(_ id: String) async throws {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        try await withFreshToken { try await client.revokeSession(sessionId: id, accessToken: $0) }
        if id == sessionId {
            clearLocalAccountState()
        } else {
            sessions.removeAll { $0.id == id }
        }
    }

    public func unlinkIdentity(_ provider: AuthProviderKind) async throws {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        let snap = try await withFreshToken { try await client.unlinkIdentity(provider, accessToken: $0) }
        applySnapshot(snap)
    }

    @discardableResult
    public func refreshHosts() async throws -> [AuthLinkedHost] {
        let res = try await withFreshToken { try await client.fetchHosts(accessToken: $0) }
        hosts = res.hosts
        applyFirstMobilePairedAt(res.firstMobilePairedAt)
        persistStateIfSignedIn()
        return res.hosts
    }

    public func linkHost(
        apiKeyHead: String,
        label: String?,
        hasPairedPhone: Bool? = nil,
        hostProof: CloudHostOwnershipProof? = nil
    ) async {
        guard isSignedIn else { return }
        if let updated = try? await withFreshToken({
            try await client.linkHost(
                apiKeyHead: apiKeyHead,
                label: label,
                hasPairedPhone: hasPairedPhone,
                hostProof: hostProof,
                accessToken: $0
            )
        }) {
            hosts = updated
            if updated.contains(where: { $0.isAutoConnectEnabled }), let existing = user, existing.firstMobilePairedAt == nil {
                applyFirstMobilePairedAt(Int64(Date().timeIntervalSince1970 * 1000))
            }
            persistStateIfSignedIn()
        }
    }

    /// Marks that this account has completed its mandatory first-time QR pairing on a mobile device,
    /// unlocking automatic Cloud Connect for all subsequent devices signed into this account.
    public func confirmQRPair(apiKeyHead: String, label: String? = nil) async {
        guard isSignedIn else { return }
        if let res = try? await withFreshToken({
            try await client.confirmQRPair(apiKeyHead: apiKeyHead, label: label, accessToken: $0)
        }) {
            hosts = res.hosts
            applyFirstMobilePairedAt(res.firstMobilePairedAt)
            persistStateIfSignedIn()
        }
    }

    /// Requests a single-use DPoP-bound bootstrap credential from the trusted Cloud Connect broker and signs
    /// the client Proof-of-Possession payload ready for the direct Socket.IO handshake to the host.
    public func connectCloudHost(
        apiKeyHead: String
    ) async throws -> (mint: CloudConnectMintResponse, bootstrap: Credentials.CloudBootstrap) {
        let identity = cloudProofIdentity()
        let deviceId = deviceIdProvider()
        let deviceName = deviceNameProvider()
        let mint = try await withFreshToken { token in
            try await client.connectCloudHost(
                apiKeyHead: apiKeyHead,
                deviceId: deviceId,
                deviceName: deviceName,
                clientPublicKey: identity.publicKeyBase64,
                accessToken: token
            )
        }
        let bootstrap = try identity.makeRedeemBootstrap(
            apiKeyHead: mint.apiKeyHead,
            deviceId: deviceId,
            bootstrapToken: mint.bootstrapToken
        )
        return (mint, bootstrap)
    }

    private func applyFirstMobilePairedAt(_ ts: Int64?) {
        guard let ts, let u = user, u.firstMobilePairedAt == nil else { return }
        user = AuthUser(
            id: u.id,
            email: u.email,
            emailVerified: u.emailVerified,
            displayName: u.displayName,
            avatarUrl: u.avatarUrl,
            status: u.status,
            createdAt: u.createdAt,
            firstMobilePairedAt: ts
        )
    }

    public func unlinkHost(apiKeyHead: String) async throws {
        let updated = try await withFreshToken { try await client.unlinkHost(apiKeyHead: apiKeyHead, accessToken: $0) }
        hosts = updated
        persistStateIfSignedIn()
    }

    public func logout() async {
        isBusy = true
        defer { isBusy = false }
        let curAccess = accessToken
        let curRefresh = refreshToken
        clearLocalAccountState()
        try? await client.logout(accessToken: curAccess, refreshToken: curRefresh)
    }

    public func logoutAll(keepCurrent: Bool) async throws {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        try await withFreshToken { try await client.logoutAll(keepCurrent: keepCurrent, accessToken: $0) }
        if keepCurrent {
            try? await refreshSessions()
        } else {
            clearLocalAccountState()
        }
    }

    /// Apple App Store Guideline 5.1.1(v) mandatory account deletion.
    public func deleteAccount() async throws {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        try await withFreshToken { try await client.deleteAccount(accessToken: $0) }
        clearLocalAccountState()
    }

    // MARK: Persistence & clean state transitions

    private func applyAuthResponse(_ res: AuthResponse) {
        let prevUserId = user?.id
        sessionId = res.session.id
        accessToken = res.session.accessToken
        accessExpiresAt = res.session.expiresAt
        refreshToken = res.session.refreshToken
        user = res.user
        identities = res.identities
        entitlement = res.entitlement
        entitlementToken = res.entitlementToken
        hosts = res.hosts
        persistStateIfSignedIn()
        if prevUserId != res.user.id {
            sessions = []
            onAccountChange?(prevUserId, res.user.id)
        }
    }

    private func applySnapshot(_ snap: AuthAccountSnapshot) {
        let prevUserId = user?.id
        user = snap.user
        identities = snap.identities
        entitlement = snap.entitlement
        entitlementToken = snap.entitlementToken
        hosts = snap.hosts
        persistStateIfSignedIn()
        if prevUserId != snap.user.id {
            onAccountChange?(prevUserId, snap.user.id)
        }
    }

    private func clearLocalAccountState() {
        let prevUserId = user?.id
        refreshInFlight?.cancel()
        refreshInFlight = nil
        sessionId = nil
        accessToken = nil
        accessExpiresAt = 0
        refreshToken = nil
        user = nil
        identities = []
        entitlement = nil
        entitlementToken = nil
        hosts = []
        sessions = []
        try? storage.remove(storageAccount)
        if prevUserId != nil {
            onAccountChange?(prevUserId, nil)
        }
    }

    private func persistStateIfSignedIn() {
        guard let sessionId, let accessToken, let refreshToken, let user, let entitlement, let entitlementToken else { return }
        let state = StoredState(
            sessionId: sessionId,
            accessToken: accessToken,
            accessExpiresAt: accessExpiresAt,
            refreshToken: refreshToken,
            user: user,
            identities: identities,
            entitlement: entitlement,
            entitlementToken: entitlementToken,
            entitlementPublicKey: entitlementPublicKey ?? providersInfo?.entitlementPublicKey,
            issuer: issuer ?? providersInfo?.issuer,
            hosts: hosts
        )
        if let data = try? JSONEncoder().encode(state), let raw = String(data: data, encoding: .utf8) {
            try? storage.set(raw, for: storageAccount)
        }
    }

    private func restorePersistedState() {
        guard let raw = try? storage.get(storageAccount),
              let data = raw.data(using: .utf8),
              let state = try? JSONDecoder().decode(StoredState.self, from: data) else {
            return
        }
        sessionId = state.sessionId
        accessToken = state.accessToken
        accessExpiresAt = state.accessExpiresAt
        refreshToken = state.refreshToken
        user = state.user
        identities = state.identities
        entitlement = state.entitlement
        entitlementToken = state.entitlementToken
        entitlementPublicKey = state.entitlementPublicKey
        issuer = state.issuer
        hosts = state.hosts
    }
}
