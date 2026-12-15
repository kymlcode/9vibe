package cc.ninevibe.transport

import cc.ninevibe.protocol.TailSeal
import java.net.URI
import java.util.UUID

/** Where to connect: the host, a tunnel, or the backend acting as relay (then with the HEAD header). */
data class HostEndpoint(
    val url: URI,
    val path: String = "/socket.io",
    val extraHeaders: Map<String, String> = emptyMap(),
) {
    /** The Origin the iOS socket library sends: the WebSocket URL's `ws(s)://host[:port]`. */
    val origin: String get() = (if (url.scheme.equals("https", true)) "wss" else "ws") + "://" + url.host.lowercase() + (if (url.port >= 0) ":${url.port}" else "")

    companion object {
        /** The header a relay routes by (docs/relay-design.md). The HEAD is routing data; the TAIL never goes here. */
        const val RELAY_HEAD_HEADER = "x-9vibe-head"
        private val keyHead = Regex("^sk-[a-z0-9]{8}-[a-np-z1-9]{8}$")

        /** When the address IS the backend's own origin, the backend is the relay and needs the HEAD to find the host. */
        fun resolved(address: URI, backend: URI?, apiKeyHead: String): HostEndpoint {
            if (backend == null || !sameOrigin(address, backend) || !keyHead.matches(apiKeyHead)) return HostEndpoint(address)
            return HostEndpoint(address, extraHeaders = mapOf(RELAY_HEAD_HEADER to apiKeyHead))
        }

        fun sameOrigin(a: URI, b: URI): Boolean {
            fun port(u: URI) = if (u.port >= 0) u.port else if (u.scheme?.lowercase() == "https") 443 else 80
            val ah = a.host?.lowercase() ?: return false
            val bh = b.host?.lowercase() ?: return false
            return ah == bh && port(a) == port(b) && a.scheme?.lowercase() == b.scheme?.lowercase()
        }
    }
}

/** Identifies this install to the host: `deviceId` never changes (approval is remembered by it); `peerId` is one connection. */
data class DeviceIdentity(val deviceId: String, val peerId: String) {
    companion object {
        /** A fresh `peerId` per connection, so a lingering socket of a killed app never collides with the new one. */
        fun fresh(deviceId: String, prefix: String = "android"): DeviceIdentity =
            DeviceIdentity(deviceId, "$deviceId:$prefix-${UUID.randomUUID().toString().replace("-", "").take(8)}")
    }
}

/** What the device proves to the host. */
data class Credentials(
    /** `sk-xxxxxxxx-xxxxxxxx`, the routing half. */
    val apiKeyHead: String,
    /** The long-term TAIL (or, when pairing, the code's 2-character tail). */
    val tail: String?,
    /** The host's X25519 key, pinned after the pairing check. With it the tail is sealed. */
    val pinnedHostX25519: String? = null,
    /** During pairing only: the code's 6-character part. */
    val tempKey: String? = null,
    /** Only tests change it (to prove a wrong value is refused). */
    val sealInfo: String = TailSeal.DEFAULT_INFO,
    /** Cloud Connect: the single-use proof that stands in for a tail until the computer hands over the real one (`device:keyIssued`). */
    val cloudBootstrap: CloudBootstrap? = null,
) {
    /** A signed, single-use Cloud Connect bootstrap (`auth.cloudBootstrap`); see `CloudProofIdentity.makeRedeemBootstrap`. */
    data class CloudBootstrap(val token: String, val clientPublicKey: String, val ts: Long, val sig: String) {
        /** Never the token or the signature. */
        override fun toString() = "CloudBootstrap(ts=$ts)"
    }

    /** Never the tail: this may end up in a log. */
    override fun toString() = "Credentials(apiKeyHead=$apiKeyHead, tail=${if (tail == null) "none" else "•••"}, pinned=${pinnedHostX25519 != null}, pairing=${tempKey != null}, cloud=${cloudBootstrap != null})"

    /** The Socket.IO `auth` object (shared/protocol.md section 6a). Built for every attempt: each seal is fresh. */
    fun handshakeAuth(identity: DeviceIdentity): Map<String, Any> {
        val auth = linkedMapOf<String, Any>("deviceId" to identity.deviceId, "peerId" to identity.peerId, "apiKey" to apiKeyHead)
        tempKey?.let { auth["tempKey"] = it }
        cloudBootstrap?.let { auth["cloudBootstrap"] = mapOf("token" to it.token, "clientPublicKey" to it.clientPublicKey, "ts" to it.ts, "sig" to it.sig) }
        val tail = tail?.takeIf { it.isNotEmpty() } ?: return auth
        val sealed = pinnedHostX25519?.let { TailSeal.seal(tail, it, sealInfo) }
        if (sealed != null) auth["keyTailSealed"] = mapOf("epk" to sealed.epk, "iv" to sealed.iv, "ct" to sealed.ct)
        else auth["keyTail"] = tail
        return auth
    }
}

sealed class RejectReason {
    /** Wrong tail. Final: the key has to be entered again. */
    object Mismatch : RejectReason()
    /** Sealed to a key the host does not hold. */
    object SealUnreadable : RejectReason()
    object ProofTimeout : RejectReason()
    /** The host's user said no. */
    object DeviceRejected : RejectReason()
    data class Other(val wire: String) : RejectReason()

    override fun toString(): String = when (this) {
        Mismatch -> "mismatch"; SealUnreadable -> "seal-unreadable"; ProofTimeout -> "proof-timeout"
        DeviceRejected -> "device-rejected"; is Other -> wire
    }

    companion object {
        fun of(wire: String?): RejectReason = when (wire) {
            "mismatch" -> Mismatch
            "seal-unreadable" -> SealUnreadable
            "proof-timeout" -> ProofTimeout
            "device-rejected" -> DeviceRejected
            else -> Other(wire ?: "unknown")
        }
    }
}

sealed class HostError(message: String) : Exception(message) {
    class Rejected(val reason: RejectReason) : HostError("rejected: $reason")
    class ConnectionLost(val reason: String) : HostError("connection lost: $reason")
    object Timeout : HostError("timed out")
    object NotAdmitted : HostError("not admitted")
    class BadReply(detail: String) : HostError(detail)
}
