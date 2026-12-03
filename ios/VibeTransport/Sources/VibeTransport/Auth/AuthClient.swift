import Foundation

/// HTTP client for 9Vibe's self-hosted authentication & account endpoints (`/api/auth/*`, `/api/me*`).
public struct AuthClient: Sendable {
    public let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL, session: URLSession = BackendClient.fastSession) {
        self.baseURL = baseURL
        self.session = session
    }

    public func fetchProviders() async throws -> AuthProvidersInfo {
        try await request(method: "GET", path: "api/auth/providers")
    }

    public func startEmailOTP(
        email: String,
        purpose: String = "login",
        accessToken: String? = nil
    ) async throws -> EmailOTPStartResponse {
        try await request(
            method: "POST",
            path: "api/auth/email/start",
            body: ["email": email, "purpose": purpose],
            accessToken: accessToken
        )
    }

    public func verifyEmailOTP(
        email: String,
        code: String,
        deviceId: String,
        platform: String,
        deviceName: String?
    ) async throws -> AuthResponse {
        var payload: [String: Any] = [
            "email": email,
            "code": code,
            "deviceId": deviceId,
            "platform": platform,
            "purpose": "login",
        ]
        if let deviceName, !deviceName.isEmpty { payload["deviceName"] = deviceName }
        return try await request(method: "POST", path: "api/auth/email/verify", body: payload)
    }

    public func linkEmailOTP(
        email: String,
        code: String,
        accessToken: String
    ) async throws -> AuthAccountSnapshot {
        try await request(
            method: "POST",
            path: "api/auth/email/verify",
            body: ["email": email, "code": code, "purpose": "link"],
            accessToken: accessToken
        )
    }

    public func signInWithApple(
        identityToken: String,
        nonce: String,
        displayName: String?,
        deviceId: String,
        platform: String,
        deviceName: String?
    ) async throws -> AuthResponse {
        var payload: [String: Any] = [
            "identityToken": identityToken,
            "nonce": nonce,
            "deviceId": deviceId,
            "platform": platform,
            "mode": "login",
        ]
        if let displayName, !displayName.isEmpty { payload["displayName"] = displayName }
        if let deviceName, !deviceName.isEmpty { payload["deviceName"] = deviceName }
        return try await request(method: "POST", path: "api/auth/apple", body: payload)
    }

    public func linkApple(
        identityToken: String,
        nonce: String,
        displayName: String?,
        accessToken: String
    ) async throws -> AuthAccountSnapshot {
        var payload: [String: Any] = [
            "identityToken": identityToken,
            "nonce": nonce,
            "mode": "link",
        ]
        if let displayName, !displayName.isEmpty { payload["displayName"] = displayName }
        return try await request(method: "POST", path: "api/auth/apple", body: payload, accessToken: accessToken)
    }

    /// Pre-mints a direct Google/GitHub authorize URL via `POST /api/auth/oauth/:provider/start`,
    /// letting clients open the provider page immediately with zero `about:blank` redirect wait.
    public func oauthStartURLAsync(
        provider: AuthProviderKind,
        pkce: AuthPKCE,
        redirectURI: String = "ninevibe://auth/callback",
        deviceId: String,
        platform: String,
        deviceName: String?
    ) async throws -> URL {
        guard provider == .google || provider == .github else {
            throw AuthError.invalidInput("Unsupported OAuth provider")
        }
        var payload: [String: Any] = [
            "clientChallenge": pkce.codeChallenge,
            "clientState": pkce.state,
            "redirectUri": redirectURI,
            "deviceId": deviceId,
            "platform": platform,
        ]
        if let deviceName, !deviceName.isEmpty { payload["deviceName"] = deviceName }
        let res: OAuthLinkStartResponse = try await request(
            method: "POST",
            path: "api/auth/oauth/\(provider.rawValue)/start",
            body: payload
        )
        guard let url = URL(string: res.authorizeUrl) else {
            throw AuthError.server(500, "Invalid authorizeUrl from backend")
        }
        return url
    }

    /// Builds the backend-brokered Google/GitHub OAuth start URL for `ASWebAuthenticationSession`.
    public func oauthStartURL(
        provider: AuthProviderKind,
        pkce: AuthPKCE,
        redirectURI: String = "ninevibe://auth/callback",
        deviceId: String,
        platform: String,
        deviceName: String?
    ) -> URL? {
        guard provider == .google || provider == .github else { return nil }
        var comps = URLComponents(url: baseURL.appendingPathComponent("api/auth/oauth/\(provider.rawValue)/start"), resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "client_challenge", value: pkce.codeChallenge),
            URLQueryItem(name: "client_state", value: pkce.state),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "device_id", value: deviceId),
            URLQueryItem(name: "platform", value: platform),
        ]
        if let deviceName, !deviceName.isEmpty {
            items.append(URLQueryItem(name: "device_name", value: deviceName))
        }
        comps?.queryItems = items
        return comps?.url
    }

    public func oauthLinkStartURL(
        provider: AuthProviderKind,
        pkce: AuthPKCE,
        redirectURI: String = "ninevibe://auth/callback",
        deviceId: String,
        platform: String,
        deviceName: String?,
        accessToken: String
    ) async throws -> URL {
        guard provider == .google || provider == .github else {
            throw AuthError.invalidInput("Unsupported OAuth provider")
        }
        var payload: [String: Any] = [
            "clientChallenge": pkce.codeChallenge,
            "clientState": pkce.state,
            "redirectUri": redirectURI,
            "deviceId": deviceId,
            "platform": platform,
        ]
        if let deviceName, !deviceName.isEmpty { payload["deviceName"] = deviceName }
        let res: OAuthLinkStartResponse = try await request(
            method: "POST",
            path: "api/auth/oauth/\(provider.rawValue)/link-start",
            body: payload,
            accessToken: accessToken
        )
        guard let url = URL(string: res.authorizeUrl) else {
            throw AuthError.server(500, "Invalid authorizeUrl from backend")
        }
        return url
    }

    public func pollOAuthStatus(
        clientState: String,
        codeVerifier: String
    ) async throws -> OAuthPollResponse {
        try await request(
            method: "POST",
            path: "api/auth/oauth/poll",
            body: ["clientState": clientState, "codeVerifier": codeVerifier]
        )
    }

    public func exchangeOAuthCode(
        code: String,
        codeVerifier: String,
        deviceId: String,
        platform: String,
        deviceName: String?
    ) async throws -> AuthResponse {
        var payload: [String: Any] = [
            "code": code,
            "codeVerifier": codeVerifier,
            "deviceId": deviceId,
            "platform": platform,
        ]
        if let deviceName, !deviceName.isEmpty { payload["deviceName"] = deviceName }
        return try await request(method: "POST", path: "api/auth/oauth/exchange", body: payload)
    }

    public func exchangeOAuthLinkCode(
        code: String,
        codeVerifier: String
    ) async throws -> AuthAccountSnapshot {
        try await request(
            method: "POST",
            path: "api/auth/oauth/exchange",
            body: ["code": code, "codeVerifier": codeVerifier]
        )
    }

    public func refresh(refreshToken: String, deviceName: String? = nil) async throws -> AuthResponse {
        var payload: [String: Any] = ["refreshToken": refreshToken]
        if let deviceName, !deviceName.isEmpty { payload["deviceName"] = deviceName }
        return try await request(method: "POST", path: "api/auth/refresh", body: payload)
    }

    public func logout(accessToken: String?, refreshToken: String?) async throws {
        var payload: [String: Any] = [:]
        if let refreshToken { payload["refreshToken"] = refreshToken }
        let _: EmptyOK = try await request(method: "POST", path: "api/auth/logout", body: payload, accessToken: accessToken)
    }

    public func logoutAll(keepCurrent: Bool, accessToken: String) async throws {
        let _: EmptyOK = try await request(
            method: "POST",
            path: "api/auth/logout-all",
            body: ["keepCurrent": keepCurrent],
            accessToken: accessToken
        )
    }

    public func fetchMe(accessToken: String) async throws -> AuthAccountSnapshot {
        try await request(method: "GET", path: "api/me", accessToken: accessToken)
    }

    public func updateDisplayName(_ displayName: String, accessToken: String) async throws -> AuthAccountSnapshot {
        try await request(
            method: "PATCH",
            path: "api/me",
            body: ["displayName": displayName],
            accessToken: accessToken
        )
    }

    public func listSessions(accessToken: String) async throws -> [AuthDeviceSession] {
        let res: AuthSessionsResponse = try await request(method: "GET", path: "api/auth/sessions", accessToken: accessToken)
        return res.sessions
    }

    public func revokeSession(sessionId: String, accessToken: String) async throws {
        let escaped = sessionId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? sessionId
        let _: EmptyOK = try await request(method: "DELETE", path: "api/auth/sessions/\(escaped)", accessToken: accessToken)
    }

    public func unlinkIdentity(_ provider: AuthProviderKind, accessToken: String) async throws -> AuthAccountSnapshot {
        try await request(method: "DELETE", path: "api/auth/identities/\(provider.rawValue)", accessToken: accessToken)
    }

    public func fetchHosts(accessToken: String) async throws -> AuthHostsResponse {
        try await request(method: "GET", path: "api/me/hosts", accessToken: accessToken)
    }

    public func linkHost(
        apiKeyHead: String,
        label: String?,
        hasPairedPhone: Bool? = nil,
        hostProof: CloudHostOwnershipProof? = nil,
        accessToken: String
    ) async throws -> [AuthLinkedHost] {
        var payload: [String: Any] = ["apiKeyHead": apiKeyHead]
        if let label, !label.isEmpty { payload["label"] = label }
        if let hasPairedPhone { payload["hasPairedPhone"] = hasPairedPhone }
        if let hostProof {
            payload["hostProof"] = [
                "ts": hostProof.ts,
                "sig": hostProof.sig,
            ]
        }
        let res: AuthHostsResponse = try await request(method: "POST", path: "api/me/hosts", body: payload, accessToken: accessToken)
        return res.hosts
    }

    public func confirmQRPair(
        apiKeyHead: String,
        label: String? = nil,
        accessToken: String
    ) async throws -> AuthHostsResponse {
        let escaped = apiKeyHead.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? apiKeyHead
        var payload: [String: Any] = [:]
        if let label, !label.isEmpty { payload["label"] = label }
        return try await request(
            method: "POST",
            path: "api/me/hosts/\(escaped)/confirm-qr-pair",
            body: payload,
            accessToken: accessToken
        )
    }

    public func connectCloudHost(
        apiKeyHead: String,
        deviceId: String,
        deviceName: String?,
        clientPublicKey: String,
        accessToken: String
    ) async throws -> CloudConnectMintResponse {
        let escaped = apiKeyHead.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? apiKeyHead
        var payload: [String: Any] = [
            "deviceId": deviceId,
            "clientPublicKey": clientPublicKey,
        ]
        if let deviceName, !deviceName.isEmpty { payload["deviceName"] = deviceName }
        return try await request(
            method: "POST",
            path: "api/me/hosts/\(escaped)/connect",
            body: payload,
            accessToken: accessToken
        )
    }

    public func unlinkHost(apiKeyHead: String, accessToken: String) async throws -> [AuthLinkedHost] {
        let escaped = apiKeyHead.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? apiKeyHead
        let res: AuthHostsResponse = try await request(method: "DELETE", path: "api/me/hosts/\(escaped)", accessToken: accessToken)
        return res.hosts
    }

    public func deleteAccount(accessToken: String) async throws {
        let _: EmptyOK = try await request(
            method: "DELETE",
            path: "api/auth/account",
            body: ["confirm": "DELETE"],
            accessToken: accessToken
        )
    }

    // MARK: HTTP plumbing

    private struct EmptyOK: Decodable {
        let ok: Bool?
    }

    private func request<T: Decodable>(
        method: String,
        path: String,
        body: [String: Any]? = nil,
        accessToken: String? = nil
    ) async throws -> T {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accessToken, !accessToken.isEmpty {
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let data: Data
        let http: HTTPURLResponse
        do {
            let (d, r) = try await session.data(for: req)
            guard let h = r as? HTTPURLResponse else {
                throw AuthError.network("Invalid HTTP response")
            }
            (data, http) = (d, h)
        } catch let err as AuthError {
            throw err
        } catch {
            throw AuthError.network((error as? URLError)?.localizedDescription ?? String(describing: error))
        }

        guard (200..<300).contains(http.statusCode) else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let msg = (json?["error"] as? String) ?? "HTTP \(http.statusCode)"
            let retryAfter = (json?["retryAfterSeconds"] as? Int)
                ?? http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            let errCode = json?["code"] as? String
            switch http.statusCode {
            case 400: throw AuthError.invalidInput(msg)
            case 401: throw AuthError.unauthorized(msg)
            case 403: throw AuthError.forbidden(msg, code: errCode)
            case 402: throw AuthError.subscriptionRequired(msg)
            case 409: throw AuthError.conflict(msg)
            case 429: throw AuthError.rateLimited(msg, retryAfter: retryAfter)
            case 503: throw AuthError.serviceUnavailable(msg)
            default: throw AuthError.server(http.statusCode, msg)
            }
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw AuthError.server(http.statusCode, "Failed to decode auth response: \(error.localizedDescription)")
        }
    }
}
