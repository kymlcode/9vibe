import Foundation
import VibeProtocol

/// A computer the user added. Everything here may be written to disk in clear; the device secret (the key TAIL)
/// is NOT part of it and lives in the Keychain under `secretAccount`.
struct HostProfile: Codable, Identifiable, Equatable, Hashable {
    var id: UUID
    var name: String
    /// Where the host (or a relay in front of it) answers: `http(s)://host[:port]`.
    var serverURL: URL
    /// Key HEAD (`sk-xxxxxxxx-xxxxxxxx`): routing data, not a secret.
    var apiKeyHead: String
    /// The host's X25519 key, pinned after the user compared the two fingerprint characters. With it the tail is
    /// sealed to this host; without it the tail would travel in clear.
    var hostX25519: String?
    var addedAt: Date
    /// Set for a computer paired with a one-time code: the backend to ask where the computer is NOW (its address
    /// changes), instead of trusting `serverURL` forever. Nil for a computer added by typing an address.
    var backendURL: URL?
    /// The computer's Ed25519 key, pinned together with `hostX25519` (paired computers only). Both were checked
    /// against the fingerprint on the computer's own screen; every later login must see exactly these keys.
    var hostEd25519: String?
    /// The 6-character part of a one-time code that has not been redeemed yet. While it is set, the secret in the
    /// Keychain is the code's 2-character tail, and the first connection redeems the code. It is cleared when the
    /// computer hands over the real key.
    var pendingTempKey: String?
    /// When the user last renamed this computer (used for cross-device LWW rename sync in Stage 4b).
    var nameUpdatedAt: Date? = nil

    var secretAccount: String { "tail.\(id.uuidString.lowercased())" }
    var isPinned: Bool { hostX25519 != nil }
}

/// What the "add a computer" form holds, and the rules for turning it into a profile. Pure, so it is unit-tested.
struct HostDraft: Equatable {
    var name = ""
    var address = ""
    var key = ""
    var hostKey = ""

    enum Problem: Error, Equatable {
        case badAddress
        case badKey
        /// Only the HEAD was given: this form cannot pair, it needs the full key.
        case keyHasNoTail
        case badHostKey
    }

    func validated(id: UUID = UUID(), now: Date = Date()) throws -> (profile: HostProfile, tail: String) {
        // The file stores dates as ISO-8601 whole seconds, so keep whole seconds in memory too: otherwise a profile read
        // back from disk is not equal to the one that was saved.
        let now = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        guard let url = Self.normalizedURL(address) else { throw Problem.badAddress }
        guard let parsed = ApiKey.parse(key) else { throw Problem.badKey }
        guard let tail = parsed.tail else { throw Problem.keyHasNoTail }
        let pinned = hostKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pinned.isEmpty, B64.decode(pinned).count != 32 { throw Problem.badHostKey }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = HostProfile(id: id, name: trimmedName.isEmpty ? (url.host ?? address) : trimmedName, serverURL: url,
                                  apiKeyHead: parsed.head, hostX25519: pinned.isEmpty ? nil : pinned, addedAt: now)
        return (profile, tail)
    }

    /// `192.168.1.5:2308` -> `http://192.168.1.5:2308` (a LAN address); `example.com` -> `https://example.com`;
    /// `wss://x` -> `https://x`. Anything with another scheme, no host, a path other than `/`, or credentials is refused.
    static func normalizedURL(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if !s.contains("://") { s = (isLocalHostName(hostPart(of: s)) ? "http://" : "https://") + s }
        guard var c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), let host = c.host, !host.isEmpty else { return nil }
        switch scheme {
        case "http", "https": c.scheme = scheme
        case "ws": c.scheme = "http"
        case "wss": c.scheme = "https"
        default: return nil
        }
        guard c.user == nil, c.password == nil, c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/" else { return nil }
        c.path = ""
        // Host names are case-insensitive but Foundation keeps the case: without this, "Relay.x" and "relay.x" would
        // be two different computers and adding the same one twice would not be recognised as a duplicate.
        c.host = host.lowercased()
        return c.url
    }

    private static func hostPart(of s: String) -> String {
        let noPath = s.split(separator: "/", maxSplits: 1).first.map(String.init) ?? s
        if noPath.hasPrefix("[") { return noPath }                        // IPv6 literal
        return noPath.split(separator: ":", maxSplits: 1).first.map(String.init) ?? noPath
    }

    /// Private/loopback addresses and `.local` names do not have a certificate to speak https with.
    static func isLocalHostName(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".local") || h.hasPrefix("[") { return true }
        let p = h.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4, p.allSatisfy({ (0...255).contains($0) }) else { return false }
        return p[0] == 10 || p[0] == 127 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }
}
