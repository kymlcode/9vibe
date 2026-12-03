import Foundation

/// Supported Phase 1 user sign-in providers.
public enum AuthProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case emailOTP = "email_otp"
    case apple = "apple"
    case google = "google"
    case github = "github"

    public var id: String { rawValue }
}

/// Capabilities reported by `GET /api/auth/providers`.
public struct AuthProvidersInfo: Codable, Equatable, Sendable {
    public struct Flags: Codable, Equatable, Sendable {
        public let emailOtp: Bool
        public let apple: Bool
        public let google: Bool
        public let github: Bool

        public init(emailOtp: Bool, apple: Bool, google: Bool, github: Bool) {
            self.emailOtp = emailOtp
            self.apple = apple
            self.google = google
            self.github = github
        }
    }

    public let issuer: String
    public let entitlementPublicKey: String
    public let cloudMintPublicKey: String?
    public let requireAuth: Bool
    public let requireSubscription: Bool
    public let providers: Flags

    /// Ed25519 public key (raw 32-byte base64) used by hosts to verify Relay Cloud Connect mint JWTs.
    public var effectiveCloudMintPublicKey: String {
        cloudMintPublicKey ?? entitlementPublicKey
    }

    public init(
        issuer: String,
        entitlementPublicKey: String,
        cloudMintPublicKey: String? = nil,
        requireAuth: Bool = false,
        requireSubscription: Bool = false,
        providers: Flags
    ) {
        self.issuer = issuer
        self.entitlementPublicKey = entitlementPublicKey
        self.cloudMintPublicKey = cloudMintPublicKey
        self.requireAuth = requireAuth
        self.requireSubscription = requireSubscription
        self.providers = providers
    }
}

public struct AuthUser: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let email: String?
    public let emailVerified: Bool
    public let displayName: String?
    public let avatarUrl: String?
    public let status: String
    public let createdAt: Int64
    public let firstMobilePairedAt: Int64?

    public init(
        id: String,
        email: String?,
        emailVerified: Bool,
        displayName: String?,
        avatarUrl: String?,
        status: String,
        createdAt: Int64,
        firstMobilePairedAt: Int64? = nil
    ) {
        self.id = id
        self.email = email
        self.emailVerified = emailVerified
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.status = status
        self.createdAt = createdAt
        self.firstMobilePairedAt = firstMobilePairedAt
    }

    public var primaryLabel: String {
        if let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let email, !email.isEmpty {
            return email
        }
        return "TAO User"
    }

    public var initials: String {
        let base = primaryLabel
        let parts = base.split(whereSeparator: { $0.isWhitespace || $0 == "@" || $0 == "." || $0 == "-" || $0 == "_" })
        if parts.count >= 2, let a = parts[0].first, let b = parts[1].first {
            return String([a, b]).uppercased()
        }
        return String(base.prefix(2)).uppercased()
    }
}

public struct AuthIdentity: Codable, Equatable, Identifiable, Sendable {
    public let provider: AuthProviderKind
    public let email: String?
    public let displayName: String?
    public let avatarUrl: String?
    public let linkedAt: Int64
    public let lastUsedAt: Int64

    public var id: String { provider.rawValue }
}

/// Phase 2 billing/subscription entitlement state (supports Apple StoreKit 2, Creem 3-day trial, and Alipay).
public struct AuthEntitlement: Codable, Equatable, Sendable {
    public let tier: String
    public let status: String
    public let provider: String?
    public let planId: String?
    public let autoRenew: Bool
    public let isEntitled: Bool
    public let trialEligible: Bool
    public let trialStartedAt: Int64?
    public let trialEndsAt: Int64?
    public let currentPeriodStart: Int64?
    public let currentPeriodEnd: Int64?

    public var effectiveExpirationDate: Date? {
        let ms = (status == "trialing" ? (trialEndsAt ?? currentPeriodEnd) : currentPeriodEnd)
        return ms.map { Date(timeIntervalSince1970: Double($0) / 1000.0) }
    }
}

public struct AuthHostKeys: Codable, Equatable, Sendable {
    public let ed: String
    public let x: String

    public init(ed: String, x: String) {
        self.ed = ed
        self.x = x
    }
}

public struct AuthLinkedHost: Codable, Equatable, Identifiable, Sendable {
    public let apiKeyHead: String
    public let label: String?
    public let linkedAt: Int64
    public let lastSeenAt: Int64
    public let firstQrPairedAt: Int64?
    public let online: Bool?
    public let canAutoConnect: Bool?
    public let hostKeys: AuthHostKeys?

    public var id: String { apiKeyHead }
    public var isOnline: Bool { online ?? false }
    public var isAutoConnectEnabled: Bool { canAutoConnect ?? (firstQrPairedAt != nil) }

    public init(
        apiKeyHead: String,
        label: String?,
        linkedAt: Int64,
        lastSeenAt: Int64,
        firstQrPairedAt: Int64? = nil,
        online: Bool? = nil,
        canAutoConnect: Bool? = nil,
        hostKeys: AuthHostKeys? = nil
    ) {
        self.apiKeyHead = apiKeyHead
        self.label = label
        self.linkedAt = linkedAt
        self.lastSeenAt = lastSeenAt
        self.firstQrPairedAt = firstQrPairedAt
        self.online = online
        self.canAutoConnect = canAutoConnect
        self.hostKeys = hostKeys
    }
}

public struct CloudHostOwnershipProof: Codable, Equatable, Sendable {
    public let ts: Int64
    public let sig: String
    public let hasPairedPhone: Bool?

    public init(ts: Int64, sig: String, hasPairedPhone: Bool? = nil) {
        self.ts = ts
        self.sig = sig
        self.hasPairedPhone = hasPairedPhone
    }
}

public struct CloudConnectMintResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let apiKeyHead: String
    public let label: String?
    public let tunnelUrl: String
    public let hostKeys: AuthHostKeys
    public let bootstrapToken: String
    public let expiresAt: Int64
    public let requiresApproval: Bool
}

public struct AuthDeviceSession: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let deviceId: String
    public let platform: String
    public let deviceName: String?
    public let ipAddress: String?
    public let createdAt: Int64
    public let lastUsedAt: Int64
    public let expiresAt: Int64
    public let current: Bool

    public var lastUsedDate: Date {
        Date(timeIntervalSince1970: Double(lastUsedAt) / 1000.0)
    }
}

public struct AuthSessionTokens: Codable, Equatable, Sendable {
    public let id: String
    public let accessToken: String
    public let refreshToken: String
    public let expiresIn: Int
    public let expiresAt: Int64
}

public struct AuthResponse: Codable, Equatable, Sendable {
    public let user: AuthUser
    public let identities: [AuthIdentity]
    public let entitlement: AuthEntitlement
    public let entitlementToken: String
    public let hosts: [AuthLinkedHost]
    public let session: AuthSessionTokens
}

public struct AuthAccountSnapshot: Codable, Equatable, Sendable {
    public let user: AuthUser
    public let identities: [AuthIdentity]
    public let entitlement: AuthEntitlement
    public let entitlementToken: String
    public let hosts: [AuthLinkedHost]
}

public struct EmailOTPStartResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let email: String
    public let expiresInSeconds: Int
    public let resendAfterSeconds: Int
    public let devCode: String?
}

public struct AuthSessionsResponse: Codable, Equatable, Sendable {
    public let sessions: [AuthDeviceSession]
}

public struct AuthHostsResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let firstMobilePairedAt: Int64?
    public let hosts: [AuthLinkedHost]
}

public struct OAuthLinkStartResponse: Codable, Equatable, Sendable {
    public let authorizeUrl: String
}

public struct OAuthPollResponse: Codable, Equatable, Sendable {
    public let status: String
    public let code: String?
    public let mode: String?
    public let provider: String?
    public let error: String?
    public let errorDescription: String?
}

public struct AuthPendingOAuth: Equatable, Sendable {
    public let provider: AuthProviderKind
    public let pkce: AuthPKCE
    public let linkToCurrentAccount: Bool
    public let createdAt: Date

    public init(provider: AuthProviderKind, pkce: AuthPKCE, linkToCurrentAccount: Bool, createdAt: Date = Date()) {
        self.provider = provider
        self.pkce = pkce
        self.linkToCurrentAccount = linkToCurrentAccount
        self.createdAt = createdAt
    }
}

public enum AuthError: Error, Equatable, LocalizedError, Sendable {
    case invalidInput(String)
    case unauthorized(String)
    case forbidden(String, code: String? = nil)
    case rateLimited(String, retryAfter: Int?)
    case conflict(String)
    case serviceUnavailable(String)
    case subscriptionRequired(String)
    case network(String)
    case server(Int, String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let m),
             .unauthorized(let m),
             .forbidden(let m, _),
             .rateLimited(let m, _),
             .conflict(let m),
             .serviceUnavailable(let m),
             .subscriptionRequired(let m),
             .network(let m),
             .server(_, let m):
            return m
        case .cancelled:
            return "Sign-in was cancelled."
        }
    }
}
