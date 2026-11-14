import Foundation

/// The list of computers plus this install's device id, as one JSON file. No secrets in here.
///
/// `deviceId` is what the host remembers an approved device by. It is created on first launch and kept in this file:
/// deleting the app (or its data) means a new id, and the host will ask its user again. That is intended.
final class ProfileStore {
    struct Snapshot: Codable, Equatable {
        var deviceId: String
        var profiles: [HostProfile]
    }

    let url: URL
    init(url: URL) { self.url = url }

    static var defaultURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("9Vibe", isDirectory: true).appendingPathComponent("hosts.json")
    }

    static func newDeviceId() -> String { "ios-" + UUID().uuidString.lowercased() }

    /// Missing file: a fresh snapshot (not written yet). Unreadable file: moved aside as `.corrupt` (never deleted,
    /// never silently overwritten) and a fresh snapshot is returned.
    func load() -> Snapshot {
        let fresh = Snapshot(deviceId: Self.newDeviceId(), profiles: [])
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

    func save(_ snapshot: Snapshot) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshot).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
