import Foundation

/// Transport client for Stage 4 host-side workspace layout & notes sync (`workspace:get`, `workspace:set`, `workspace:updated`).
/// Carries opaque JSON `Data` so `VibeTransport` stays decoupled from `VibeWorkspace`.
@MainActor
public final class RemoteWorkspaceSync {
    public struct FetchResult: Equatable, Sendable {
        public var exists: Bool
        public var revision: Int
        public var docData: Data?

        public init(exists: Bool, revision: Int, docData: Data?) {
            self.exists = exists
            self.revision = revision
            self.docData = docData
        }
    }

    public struct PushResult: Equatable, Sendable {
        public var changed: Bool
        public var merged: Bool
        public var revision: Int
        public var docData: Data

        public init(changed: Bool, merged: Bool, revision: Int, docData: Data) {
            self.changed = changed
            self.merged = merged
            self.revision = revision
            self.docData = docData
        }
    }

    public struct LiveUpdate: Equatable, Sendable {
        public var revision: Int
        public var originDeviceId: String?
        public var docData: Data

        public init(revision: Int, originDeviceId: String?, docData: Data) {
            self.revision = revision
            self.originDeviceId = originDeviceId
            self.docData = docData
        }
    }

    public enum SyncError: Error, Equatable, LocalizedError {
        case notConnected
        case invalidPayload
        case hostRefused(String)

        public var errorDescription: String? {
            switch self {
            case .notConnected: "Not connected to the computer."
            case .invalidPayload: "Malformed workspace sync payload."
            case .hostRefused(let msg): msg
            }
        }
    }

    private let connection: @MainActor () -> HostConnection?

    public init(connection: @escaping @MainActor () -> HostConnection?) {
        self.connection = connection
    }

    private func requireConnection() throws -> HostConnection {
        guard let conn = connection() else { throw SyncError.notConnected }
        return conn
    }

    /// Reads the latest workspace sync document stored on the host (`workspace:get`).
    public func fetch(timeout: TimeInterval = 5) async throws -> FetchResult {
        let conn = try requireConnection()
        let reply = try await conn.request("workspace:get", [:], timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            throw SyncError.hostRefused((reply as? [String: Any])?["error"] as? String ?? "workspace:get failed")
        }
        let exists = dict["exists"] as? Bool ?? false
        let revision = RemoteFiles.int(dict["revision"]) ?? 0
        var docData: Data? = nil
        if exists, let docObj = dict["doc"] as? [String: Any] {
            docData = try JSONSerialization.data(withJSONObject: docObj, options: [.sortedKeys])
        }
        return FetchResult(exists: exists, revision: revision, docData: docData)
    }

    /// Pushes a workspace sync document to the host (`workspace:set`), returning the canonical merged document and revision.
    public func push(docData: Data, baseRevision: Int, timeout: TimeInterval = 8) async throws -> PushResult {
        let conn = try requireConnection()
        guard let docObj = try JSONSerialization.jsonObject(with: docData) as? [String: Any] else {
            throw SyncError.invalidPayload
        }
        let payload: [String: Any] = [
            "baseRevision": baseRevision,
            "doc": docObj,
        ]
        let reply = try await conn.request("workspace:set", payload, timeout: timeout)
        guard let dict = reply as? [String: Any], dict["ok"] as? Bool == true else {
            throw SyncError.hostRefused((reply as? [String: Any])?["error"] as? String ?? "workspace:set failed")
        }
        guard let nextObj = dict["doc"] as? [String: Any] else {
            throw SyncError.invalidPayload
        }
        let nextData = try JSONSerialization.data(withJSONObject: nextObj, options: [.sortedKeys])
        return PushResult(
            changed: dict["changed"] as? Bool ?? true,
            merged: dict["merged"] as? Bool ?? false,
            revision: RemoteFiles.int(dict["revision"]) ?? baseRevision,
            docData: nextData
        )
    }

    /// Parses an incoming `workspace:updated` broadcast event payload.
    public static func parseUpdate(_ items: [Any]) -> LiveUpdate? {
        guard let dict = items.first as? [String: Any],
              let docObj = dict["doc"] as? [String: Any],
              let docData = try? JSONSerialization.data(withJSONObject: docObj, options: [.sortedKeys]) else {
            return nil
        }
        let revision = RemoteFiles.int(dict["revision"]) ?? 0
        let origin = dict["originDeviceId"] as? String
        return LiveUpdate(revision: revision, originDeviceId: origin, docData: docData)
    }
}
