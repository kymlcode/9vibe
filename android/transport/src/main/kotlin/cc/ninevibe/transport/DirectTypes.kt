package cc.ninevibe.transport

import java.net.Inet6Address
import java.net.InetAddress
import java.util.UUID

/** How a direct connection runs (shared/protocol.md 1b). */
enum class DirectPath {
    /** Both ends are on the same local network. */
    SameNetwork,
    Internet;

    companion object {
        /** `local` and `remote` are the two addresses the connection ended up using. */
        fun between(local: String, remote: String): DirectPath {
            if (isPrivate(remote)) return SameNetwork
            val ours = ipv6Network(local)
            return if (ours != null && ours == ipv6Network(remote)) SameNetwork else Internet
        }

        internal fun isPrivate(address: String): Boolean {
            val parts = address.split('.')
            if (parts.size == 4) {
                val n = parts.map { it.toIntOrNull()?.takeIf { v -> v in 0..255 } ?: return false }
                return n[0] == 10 || (n[0] == 172 && n[1] in 16..31) || (n[0] == 192 && n[1] == 168) || (n[0] == 169 && n[1] == 254)
            }
            val net = ipv6Network(address) ?: return false
            val a = net[0].toInt() and 0xff; val b = net[1].toInt() and 0xff
            return a and 0xfe == 0xfc || (a == 0xfe && b and 0xc0 == 0x80)
        }

        /** The first 64 bits of an IPv6 literal (a scope after `%` is dropped); null for anything else. Never asks a resolver. */
        private fun ipv6Network(address: String): List<Byte>? {
            val bare = address.substringBefore('%')
            if (!bare.contains(':') || !bare.all { it.isDigit() || it in 'a'..'f' || it in 'A'..'F' || it == ':' || it == '.' }) return null
            val raw = try { InetAddress.getByName(bare) } catch (_: Exception) { return null }
            return (raw as? Inet6Address)?.address?.take(8)
        }
    }
}

/** One id per attempt, 8 to 64 of `[A-Za-z0-9-]` (shared/protocol.md 1b). It names the attempt at the computer, in `direct:close` too. */
object DirectIds {
    private val valid = Regex("^[A-Za-z0-9-]{8,64}$")
    fun fresh(): String = UUID.randomUUID().toString().lowercase()
    fun isValid(id: String) = valid.matches(id)
}

/** Why a link did not come up, or ended. */
sealed class DirectFailure(message: String) : Exception(message) {
    object Library : DirectFailure("webrtc library")
    /** The computer said no (`direct:offer` / `direct:punch` answered with `success:false`). */
    class Refused(val reason: String) : DirectFailure("refused: $reason")
    /** The answer was not signed by the pinned key: somebody in between. */
    object BadSignature : DirectFailure("bad signature")
    /** No data channel in time. */
    object NotOpened : DirectFailure("not opened")
    object Closed : DirectFailure("closed")
}

/** `DirectLink.open`: every way was tried, and the same network will not give another answer soon. */
class DirectLinkUnlikely : Exception("no direct way likely")

/** One attempt at a direct connection, made by the module that has the WebRTC library (`direct`). Callbacks may come from any thread. */
interface DirectLink {
    /** Known once [open] has returned. */
    val path: DirectPath?
    /** [open] has returned and the link has not broken since. */
    val isUsable: Boolean
    /** The link broke after [open] returned. Not called for [close]. */
    var onClosed: (() -> Unit)?
    /** Returns where a [HostConnection] reaches the computer over this link. [close] while it runs makes it throw. */
    suspend fun open(): HostEndpoint
    fun close()
}

/** What the computer says about itself (`serverInfo`: its version, platform and switches; `caps`: shared/protocol.md 1b). */
data class HostServerInfo(
    val supportsDirect: Boolean,
    val supportsPunch: Boolean,
    val version: String? = null,
    val platform: String? = null,
    val daemonMode: Boolean = false,
    val remoteAvailable: Boolean = false,
    val artifactEnabled: Boolean = false,
    val canSelfUpdate: Boolean = false,
    val updateAvailable: String? = null,
    val mcpClients: List<String> = emptyList(),
) {
    val platformLabel: String
        get() = when (platform?.lowercase()) { "darwin" -> "macOS"; "linux" -> "Linux"; "win32" -> "Windows"; else -> platform ?: "Unknown" }

    companion object {
        fun parse(items: List<Any?>): HostServerInfo? {
            val dict = items.firstOrNull() as? org.json.JSONObject ?: return null
            val caps = dict.optJSONObject("caps")
            fun on(name: String) = (caps?.opt(name) as? Number)?.toInt() == 1
            fun text(key: String) = (dict.opt(key) as? String)?.takeIf { it.isNotEmpty() }
            val update = text("updateAvailable") ?: dict.optJSONObject("updateAvailable")?.optString("latest")?.takeIf { it.isNotEmpty() }
            val clients = dict.optJSONArray("mcpClients")?.let { a -> (0 until a.length()).mapNotNull { a.opt(it) as? String } } ?: emptyList()
            return HostServerInfo(
                on("direct"), on("punch"), text("version"), text("platform"),
                dict.opt("daemonMode") == true, dict.opt("remoteAvailable") == true, dict.opt("artifactEnabled") == true,
                dict.opt("canSelfUpdate") == true, update, clients,
            )
        }
    }
}
