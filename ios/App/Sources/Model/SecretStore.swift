import Foundation
import Security

/// Where device secrets (key tails) are kept. Never UserDefaults, never a file.
protocol SecretStore: AnyObject {
    func get(_ account: String) throws -> String?
    func set(_ value: String, for account: String) throws
    func remove(_ account: String) throws
}

enum SecretStoreError: Error, Equatable, CustomStringConvertible {
    case keychain(OSStatus)
    var description: String {
        switch self {
        case .keychain(let status):
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
            return "Keychain error \(status): \(text)"
        }
    }
}

/// iOS Keychain. Items are readable after the first unlock (so a reconnect can happen while the phone is locked
/// but has been used since boot) and never leave this device (no iCloud sync, not restored onto another phone).
final class KeychainSecretStore: SecretStore {
    private let service: String

    init(service: String = "cc.9vibe.ios.credentials") { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    func get(_ account: String) throws -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SecretStoreError.keychain(status) }
        return (out as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    func set(_ value: String, for account: String) throws {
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

    func remove(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretStoreError.keychain(status) }
    }
}

/// For tests and previews only.
final class InMemorySecretStore: SecretStore {
    private(set) var items: [String: String] = [:]
    var failWrites = false
    func get(_ account: String) throws -> String? { items[account] }
    func set(_ value: String, for account: String) throws {
        if failWrites { throw SecretStoreError.keychain(errSecIO) }
        items[account] = value
    }
    func remove(_ account: String) throws { items[account] = nil }
}
