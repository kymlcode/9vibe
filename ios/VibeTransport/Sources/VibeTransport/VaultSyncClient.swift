import Foundation
import VibeProtocol

/// Stage 4b HTTP client for the self-hosted backend's end-to-end encrypted workspace sync vault (`/api/vault/workspace`).
///
/// Every request is authenticated with an Ed25519 signature derived from the user's `SyncVaultKey`, and all workspace
/// payloads are encrypted/decrypted locally with AES-256-GCM before touching the network.
public struct VaultSyncClient: Sendable {
    public struct FetchResult: Equatable, Sendable {
        public let exists: Bool
        public let vaultId: String
        public let revision: Int
        public let plaintext: Data?
        public let updatedAt: Int64?

        public init(exists: Bool, vaultId: String, revision: Int, plaintext: Data?, updatedAt: Int64?) {
            self.exists = exists
            self.vaultId = vaultId
            self.revision = revision
            self.plaintext = plaintext
            self.updatedAt = updatedAt
        }
    }

    public enum PushOutcome: Equatable, Sendable {
        case saved(revision: Int, updatedAt: Int64)
        /// Another device updated the vault concurrently; `plaintext` holds the decrypted latest server bundle for LWW merge.
        case conflict(revision: Int, plaintext: Data?, updatedAt: Int64?)
    }

    public enum VaultError: Error, Equatable {
        case unauthorized
        case payloadTooLarge
        case rateLimited
        case decryptFailed
        case unreachable(String)
        case badReply(String)
    }

    public let baseURL: URL
    private let session: URLSession
    private let nowMs: @Sendable () -> Int64

    public init(
        baseURL: URL,
        session: URLSession = .shared,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.baseURL = baseURL
        self.session = session
        self.nowMs = nowMs
    }

    public func fetch(using key: SyncVaultKey) async throws -> FetchResult {
        let (data, http) = try await send(method: "GET", body: nil, using: key)
        guard http.statusCode == 200 else { throw mapStatusError(http.statusCode, data: data) }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let exists = json["exists"] as? Bool,
              let revision = json["revision"] as? Int else {
            throw VaultError.badReply("malformed vault GET response")
        }
        let vaultId = (json["vaultId"] as? String) ?? key.vaultId
        let updatedAt = (json["updatedAt"] as? NSNumber)?.int64Value
        if !exists {
            return FetchResult(exists: false, vaultId: vaultId, revision: 0, plaintext: nil, updatedAt: nil)
        }
        guard let ct = json["ciphertext"] as? String else {
            throw VaultError.badReply("missing ciphertext")
        }
        do {
            let plain = try key.open(ct)
            return FetchResult(exists: true, vaultId: vaultId, revision: revision, plaintext: plain, updatedAt: updatedAt)
        } catch {
            throw VaultError.decryptFailed
        }
    }

    public func push(plaintext: Data, baseRevision: Int, using key: SyncVaultKey) async throws -> PushOutcome {
        let ct: String
        do {
            ct = try key.seal(plaintext)
        } catch {
            throw VaultError.badReply("failed to encrypt vault payload")
        }
        let bodyDict: [String: Any] = ["baseRevision": baseRevision, "ciphertext": ct]
        let body = try JSONSerialization.data(withJSONObject: bodyDict, options: [.sortedKeys])
        let (data, http) = try await send(method: "PUT", body: body, using: key)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]

        if http.statusCode == 200 {
            guard let rev = json?["revision"] as? Int else { throw VaultError.badReply("missing revision") }
            let ts = (json?["updatedAt"] as? NSNumber)?.int64Value ?? nowMs()
            return .saved(revision: rev, updatedAt: ts)
        }
        if http.statusCode == 409 {
            guard let rev = json?["revision"] as? Int else { throw VaultError.badReply("missing conflict revision") }
            let ts = (json?["updatedAt"] as? NSNumber)?.int64Value
            let exists = (json?["exists"] as? Bool) ?? (rev > 0)
            if exists, let remoteCt = json?["ciphertext"] as? String {
                do {
                    let plain = try key.open(remoteCt)
                    return .conflict(revision: rev, plaintext: plain, updatedAt: ts)
                } catch {
                    throw VaultError.decryptFailed
                }
            }
            return .conflict(revision: rev, plaintext: nil, updatedAt: ts)
        }
        throw mapStatusError(http.statusCode, data: data)
    }

    @discardableResult
    public func delete(using key: SyncVaultKey) async throws -> Bool {
        let (data, http) = try await send(method: "DELETE", body: nil, using: key)
        guard http.statusCode == 200 else { throw mapStatusError(http.statusCode, data: data) }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (json?["deleted"] as? Bool) ?? true
    }

    // MARK: signing & HTTP

    private func send(method: String, body: Data?, using key: SyncVaultKey) async throws -> (Data, HTTPURLResponse) {
        let endpoint = baseURL.appendingPathComponent("api/vault/workspace")
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        request.timeoutInterval = 15
        let ts = nowMs()
        let sig: String
        do {
            sig = try key.signRequest(method: method, path: SyncVaultKey.vaultPath, timestampMs: ts, body: body ?? Data())
        } catch {
            throw VaultError.badReply("signing failed")
        }
        request.setValue(key.publicKeyBase64, forHTTPHeaderField: SyncVaultKey.pubHeader)
        request.setValue(String(ts), forHTTPHeaderField: SyncVaultKey.tsHeader)
        request.setValue(sig, forHTTPHeaderField: SyncVaultKey.sigHeader)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        do {
            let (d, r) = try await session.data(for: request)
            guard let h = r as? HTTPURLResponse else { throw VaultError.badReply("not an HTTP response") }
            return (d, h)
        } catch let e as VaultError {
            throw e
        } catch {
            throw VaultError.unreachable((error as? URLError)?.localizedDescription ?? String(describing: error))
        }
    }

    private func mapStatusError(_ status: Int, data: Data) -> VaultError {
        switch status {
        case 401, 403: return .unauthorized
        case 413: return .payloadTooLarge
        case 429: return .rateLimited
        default:
            let msg = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String
            return .badReply(msg ?? "HTTP \(status)")
        }
    }
}
