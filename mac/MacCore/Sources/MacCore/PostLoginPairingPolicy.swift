import Foundation

/// Decides whether the Mac app should present the post-login QR pairing screen after sign-in,
/// or enter the Workbench directly because an external/mobile device has already paired with this Mac.
public enum PostLoginPairingPolicy {
    /// Reserved deviceId used by the host's local loopback UI (never a paired mobile client).
    public static let localUIDeviceId = "local-ui"

    /// Auto-assigned labels used by this Mac's own Workbench self-connection across locales and versions.
    private static let localWorkbenchSelfLabels: Set<String> = [
        "tao workbench (this mac)",
        "tao 工作台（本机）",
        "tao 工作台(本机)",
        "9vibe workbench (this mac)",
        "9vibe 工作台（本机）",
        "9vibe 工作台(本机)",
    ]

    /// Location of the local host's persisted approved-device registry (`~/.9vibe/config/approvedDevices.json`,
    /// honoring `VIBE9_HOME` when set).
    public static func approvedDevicesFileURL(
        home: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let root: String
        if let override = environment["VIBE9_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
            root = override
        } else {
            root = (home as NSString).appendingPathComponent(".9vibe")
        }
        return URL(fileURLWithPath: root, isDirectory: true)
            .appendingPathComponent("config", isDirectory: true)
            .appendingPathComponent("approvedDevices.json", isDirectory: false)
    }

    /// Reads approved device IDs and optional labels directly from `approvedDevices.json` as an instant fallback
    /// when the local host hasn't completed its first poll yet. Never reads secrets or key material.
    public static func loadApprovedDevicesFromDisk(at url: URL) -> [ApprovedDevice] {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }
        if let legacyArray = json as? [String] {
            return legacyArray.map { ApprovedDevice(deviceId: $0, label: nil, approvedAt: nil) }
        }
        guard let map = json as? [String: Any] else { return [] }
        return map.compactMap { deviceId, rawMeta -> ApprovedDevice? in
            let meta = rawMeta as? [String: Any]
            let rawLabel = (meta?["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (rawLabel?.isEmpty == false) ? rawLabel : nil
            let approvedAt = meta?["approvedAt"] as? String
            return ApprovedDevice(deviceId: deviceId, label: label, approvedAt: approvedAt)
        }
    }

    /// Filters an approved-device list down to external/mobile paired clients (excluding this Mac's own
    /// workbench connection, the reserved `local-ui` ID, and orphaned self-workbench entries).
    public static func externalPairedDevices(
        in devices: [ApprovedDevice],
        ownDeviceId: String
    ) -> [ApprovedDevice] {
        let own = ownDeviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        return devices.filter { device in
            let id = device.deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, id != own, id != localUIDeviceId else { return false }
            if id.lowercased().hasPrefix("mac-"),
               let label = device.label?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               localWorkbenchSelfLabels.contains(label) {
                return false
            }
            return true
        }
    }

    /// Returns `true` when this Mac already has at least one paired external/mobile device.
    /// Uses live host devices whenever the host has completed a poll; falls back to `approvedDevices.json`
    /// only before the host's first status poll completes so sign-in never flashes the QR screen unnecessarily.
    public static func hasPairedExternalDevice(
        liveDevices: [ApprovedDevice],
        hostPolled: Bool,
        diskDevices: [ApprovedDevice],
        ownDeviceId: String
    ) -> Bool {
        if hostPolled {
            return !externalPairedDevices(in: liveDevices, ownDeviceId: ownDeviceId).isEmpty
        }
        if !externalPairedDevices(in: liveDevices, ownDeviceId: ownDeviceId).isEmpty {
            return true
        }
        return !externalPairedDevices(in: diskDevices, ownDeviceId: ownDeviceId).isEmpty
    }

    /// Returns `true` only when no external/mobile device has paired yet, so the user should be guided through QR pairing.
    public static func shouldPromptPairingAfterSignIn(
        liveDevices: [ApprovedDevice],
        hostPolled: Bool,
        diskDevices: [ApprovedDevice],
        ownDeviceId: String
    ) -> Bool {
        !hasPairedExternalDevice(
            liveDevices: liveDevices,
            hostPolled: hostPolled,
            diskDevices: diskDevices,
            ownDeviceId: ownDeviceId
        )
    }
}
