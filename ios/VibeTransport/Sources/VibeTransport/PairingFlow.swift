import Foundation
import VibeProtocol

/// A computer whose keys were checked against the fingerprint on its own screen. Everything needed to connect for the
/// first time; nothing here came from trusting the backend about WHICH keys the computer has.
public struct PairedHost: Equatable, Sendable {
    public let apiKeyHead: String
    /// Where the computer answers right now (will change; re-resolved on every later login).
    public let tunnelURL: URL
    public let hostKeys: HostKeys
    /// The 6-character part, sent in the handshake so the host knows which code is being redeemed.
    public let tempKey: String
    /// The 2-character proof the person is holding the code. Sealed to `hostKeys.x25519` when sent.
    public let codeTail: String
}

public enum PairingError: Error, Equatable {
    /// Not a pairing code or link.
    case notACode
    /// The code has no fingerprint (an older host, or a bare `?k=` link): the keys the backend returns cannot be
    /// checked, so this app does not pair with it.
    case missingFingerprint
    /// The backend refused or could not answer.
    case backend(BackendError)
    /// The backend gave no keys for this computer.
    case hostKeysMissing
    /// The keys the backend returned are not the keys on the computer's screen. Nothing was sent to them.
    case fingerprintMismatch
    /// The backend returned something that is not a key HEAD, or a different computer than the code named.
    case wrongComputer
}

/// Pairing with a one-time code (shared/protocol.md section 3b): the code carries the host's own fingerprint, the
/// backend only routes, and the keys it returns are accepted only if they hash to that fingerprint.
public enum PairingFlow {
    public static func pair(code text: String, backend: BackendClient) async throws -> PairedHost {
        // Refuse before any network call, so a code that can never be verified costs nothing.
        guard let input = PairingInput.parse(text), input.tail != nil else { throw PairingError.notACode }
        guard input.fp2 != nil else { throw PairingError.missingFingerprint }
        let resolved: ResolvedHost
        do { resolved = try await backend.resolve(tempKey: input.tempKey) } catch let e as BackendError { throw PairingError.backend(e) }
        return try verify(input, resolved)
    }

    /// The decision, with no I/O: accept the backend's answer only when it matches the fingerprint in the code.
    public static func verify(_ input: PairingInput, _ resolved: ResolvedHost) throws -> PairedHost {
        guard let tail = input.tail, let fp2 = input.fp2 else { throw PairingError.missingFingerprint }
        guard let keys = resolved.hostKeys, keys.isWellFormed else { throw PairingError.hostKeysMissing }
        // Keyed with the code's tail, which the backend never sees: it cannot grind keys that pass (docs/pairing-decision.md).
        guard HostFingerprint.pairingCheck(tail: tail, ed25519PublicKey: keys.ed25519, x25519PublicKey: keys.x25519) == fp2 else {
            throw PairingError.fingerprintMismatch
        }
        guard let key = ApiKey.parse(resolved.apiKeyHead), !key.hasTail else { throw PairingError.wrongComputer }
        if let echoed = resolved.tempKey, echoed.uppercased() != input.tempKey { throw PairingError.wrongComputer }
        return PairedHost(apiKeyHead: key.head, tunnelURL: resolved.tunnelURL, hostKeys: keys, tempKey: input.tempKey, codeTail: tail)
    }

    /// Later logins: the backend only says where the computer is now. The keys it claims must be exactly the pinned ones.
    public static func confirmPinned(_ resolved: ResolvedHost, pinned: HostKeys) throws {
        guard let keys = resolved.hostKeys else { throw PairingError.hostKeysMissing }
        guard keys == pinned else { throw PairingError.fingerprintMismatch }
    }
}
