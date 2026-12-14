package cc.ninevibe.transport

import cc.ninevibe.protocol.ApiKey
import cc.ninevibe.protocol.HostFingerprint
import cc.ninevibe.protocol.PairingInput
import java.net.URI

/** A computer whose keys passed the check in its own pairing code. Everything needed for the first connection. */
data class PairedHost(
    val apiKeyHead: String,
    /** Where it answers right now (re-resolved on every later login). */
    val address: URI,
    val hostKeys: HostKeys,
    /** The 6-character part, sent in the handshake so the host knows which code is redeemed. */
    val tempKey: String,
    /** The 2 characters that prove the person holds the code; sealed to `hostKeys.x25519` when sent. */
    val codeTail: String,
) {
    /** Never the code's tail: this may end up in a log. */
    override fun toString() = "PairedHost(apiKeyHead=$apiKeyHead, address=$address, hostKeys=$hostKeys)"
}

sealed class PairingError(message: String) : Exception(message) {
    object NotACode : PairingError("not a pairing code")
    /** An older host's code (or a bare `?k=` link): the keys cannot be checked, so the app does not pair. */
    object MissingCheck : PairingError("the code has no check")
    class Backend(val error: BackendError) : PairingError(error.message ?: "backend")
    object HostKeysMissing : PairingError("no host keys")
    /** The backend's keys are not the ones on the computer's screen. Nothing was sent to them. */
    object CheckMismatch : PairingError("keys do not match the code")
    object WrongComputer : PairingError("another computer answered")
}

/** Pairing with a one-time code (shared/protocol.md section 3b): the backend only routes; its keys must pass the code's check. */
object PairingFlow {
    suspend fun pair(code: String, backend: BackendClient): PairedHost {
        // Refused before any request: a code that can never be checked costs nothing.
        val input = PairingInput.parse(code)?.takeIf { it.tail != null } ?: throw PairingError.NotACode
        if (input.fp2 == null) throw PairingError.MissingCheck
        val resolved = try { backend.resolve(input.tempKey) } catch (e: BackendError) { throw PairingError.Backend(e) }
        return verify(input, resolved)
    }

    /** The decision, no I/O. */
    fun verify(input: PairingInput, resolved: ResolvedHost): PairedHost {
        val tail = input.tail ?: throw PairingError.MissingCheck
        val check = input.fp2 ?: throw PairingError.MissingCheck
        val keys = resolved.hostKeys?.takeIf { it.isWellFormed } ?: throw PairingError.HostKeysMissing
        // Keyed with the code's tail, which the backend never sees (docs/pairing-decision.md).
        if (HostFingerprint.pairingCheck(tail, keys.ed25519, keys.x25519) != check) throw PairingError.CheckMismatch
        val key = ApiKey.parse(resolved.apiKeyHead)?.takeIf { !it.hasTail } ?: throw PairingError.WrongComputer
        resolved.tempKey?.let { if (it.uppercase() != input.tempKey) throw PairingError.WrongComputer }
        return PairedHost(key.head, resolved.address, keys, input.tempKey, tail)
    }

    /** Later logins: the backend only says where; the keys it names must be exactly the pinned ones. */
    fun confirmPinned(resolved: ResolvedHost, pinned: HostKeys) {
        val keys = resolved.hostKeys ?: throw PairingError.HostKeysMissing
        if (keys != pinned) throw PairingError.CheckMismatch
    }
}
