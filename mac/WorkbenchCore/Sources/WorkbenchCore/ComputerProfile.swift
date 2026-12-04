import Foundation
import Security
import VibeProtocol
import VibeTransport

/// A computer the workbench talks to. Written to disk in clear; the device secret (the key TAIL) is NOT part of it and
/// lives in the Keychain under `secretAccount`.
public struct ComputerProfile: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The host running on this Mac, reached over loopback.
        case thisMac
        /// Another computer, found through the backend (its address changes).
        case remote
    }

    public var id: UUID
    public var name: String
    public var kind: Kind
    /// Where the host answers: loopback for this Mac, the last known address for a remote computer.
    public var serverURL: URL
    /// Key HEAD (`sk-xxxxxxxx-xxxxxxxx`): routing data, not a secret.
    public var apiKeyHead: String
    /// Both host keys, pinned at pairing after they matched the fingerprint inside the one-time code.
    public var hostX25519: String?
    public var hostEd25519: String?
    /// Remote computers only: the backend to ask where the computer is now.
    public var backendURL: URL?
    /// The 6-character part of a one-time code not yet redeemed; while set, the Keychain holds the code's 2-character tail.
    public var pendingTempKey: String?
    public var addedAt: Date

    public init(id: UUID = UUID(), name: String, kind: Kind, serverURL: URL, apiKeyHead: String,
                hostX25519: String? = nil, hostEd25519: String? = nil, backendURL: URL? = nil,
                pendingTempKey: String? = nil, addedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.serverURL = serverURL
        self.apiKeyHead = apiKeyHead
        self.hostX25519 = hostX25519
        self.hostEd25519 = hostEd25519
        self.backendURL = backendURL
        self.pendingTempKey = pendingTempKey
        self.addedAt = Date(timeIntervalSince1970: addedAt.timeIntervalSince1970.rounded(.down))
    }

    public var secretAccount: String { "tail.\(id.uuidString.lowercased())" }

    /// Builds the profile for a computer whose keys were just checked against the code's fingerprint.
    /// This Mac is dialled on loopback with no backend (the pinned keys are the identity); a remote computer keeps the
    /// backend so every later login re-resolves its address and re-checks the pinned keys.
    public static func paired(_ paired: PairedHost, name: String, kind: Kind, backendURL: URL,
                              loopbackURL: URL = URL(string: "http://127.0.0.1:2308")!) -> ComputerProfile {
        Self.paired(apiKeyHead: paired.apiKeyHead, tunnelURL: paired.tunnelURL, hostKeys: paired.hostKeys,
                    tempKey: paired.tempKey, name: name, kind: kind, backendURL: backendURL, loopbackURL: loopbackURL)
    }

    public static func paired(apiKeyHead: String, tunnelURL: URL, hostKeys: HostKeys, tempKey: String, name: String,
                              kind: Kind, backendURL: URL,
                              loopbackURL: URL = URL(string: "http://127.0.0.1:2308")!) -> ComputerProfile {
        ComputerProfile(name: name, kind: kind,
                        serverURL: kind == .thisMac ? loopbackURL : tunnelURL,
                        apiKeyHead: apiKeyHead,
                        hostX25519: hostKeys.x25519, hostEd25519: hostKeys.ed25519,
                        backendURL: kind == .thisMac ? nil : backendURL,
                        pendingTempKey: tempKey)
    }
}

/// The key this Mac's own host uses right now, as its loopback API gives it: enough to connect without a one-time code, without
/// the backend, and with remote access off.
public struct LocalHostKey: Equatable, Sendable {
    public let apiKeyHead: String
    public let tail: String
    public let hostKeys: HostKeys

    /// Nil when `key` is not `sk-{machine8}-{rand8}-{rand8}`.
    public init?(key: String, hostKeys: HostKeys) {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "sk", parts.dropFirst().allSatisfy({ $0.count == 8 }) else { return nil }
        apiKeyHead = parts.dropLast().joined(separator: "-")
        tail = String(parts[3])
        self.hostKeys = hostKeys
    }

    /// The profile for this Mac. `replacing` keeps the identity of an earlier one, so the selection and conversations stay.
    public func profile(name: String, replacing old: ComputerProfile? = nil,
                        loopbackURL: URL = URL(string: "http://127.0.0.1:2308")!) -> ComputerProfile {
        ComputerProfile(id: old?.id ?? UUID(), name: old?.name ?? name, kind: .thisMac, serverURL: loopbackURL, apiKeyHead: apiKeyHead,
                        hostX25519: hostKeys.x25519, hostEd25519: hostKeys.ed25519, addedAt: old?.addedAt ?? Date())
    }
}

/// Where device secrets (key tails) are kept. Never UserDefaults, never a file.
public protocol SecretStore: AnyObject {
    func get(_ account: String) throws -> String?
    func set(_ value: String, for account: String) throws
    func remove(_ account: String) throws
}

public enum SecretStoreError: Error, Equatable {
    case keychain(OSStatus)
}

/// macOS Keychain, this device only, readable after the first unlock (the workbench reconnects in the background).
public final class KeychainSecretStore: SecretStore {
    private let service: String

    public init(service: String = "cc.9vibe.mac.workbench.credentials") { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func get(_ account: String) throws -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
        return (out as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    public func set(_ value: String, for account: String) throws {
        let data = Data(value.utf8)
        let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw SecretStoreError.keychain(update) }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
    }

    public func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretStoreError.keychain(status) }
    }
}

/// For tests and previews only.
public final class InMemorySecretStore: SecretStore {
    public private(set) var items: [String: String] = [:]
    public init() {}
    public func get(_ account: String) throws -> String? { items[account] }
    public func set(_ value: String, for account: String) throws { items[account] = value }
    public func remove(_ account: String) throws { items[account] = nil }
}

/// The computers plus this install's device id, as one JSON file (no secrets). Writes are atomic; an unreadable file is
/// moved aside (never silently overwritten) and a fresh snapshot is returned.
public final class ComputerStore {
    public struct Snapshot: Codable, Equatable, Sendable {
        public var deviceId: String
        public var computers: [ComputerProfile]

        public init(deviceId: String, computers: [ComputerProfile]) {
            self.deviceId = deviceId
            self.computers = computers
        }
    }

    public let url: URL
    public init(url: URL = ComputerStore.defaultURL) { self.url = url }

    public static var defaultURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("9Vibe", isDirectory: true).appendingPathComponent("mac-workbench.json")
    }

    public static func newDeviceId() -> String { "mac-" + UUID().uuidString.lowercased() }

    public func load() -> Snapshot {
        let fresh = Snapshot(deviceId: Self.newDeviceId(), computers: [])
        guard FileManager.default.fileExists(atPath: url.path) else { return fresh }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Snapshot.self, from: Data(contentsOf: url))
        } catch {
            let aside = url.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            return fresh
        }
    }

    public func save(_ snapshot: Snapshot) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshot).write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
