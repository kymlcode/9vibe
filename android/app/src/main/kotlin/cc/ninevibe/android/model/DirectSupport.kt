package cc.ninevibe.android.model

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import cc.ninevibe.direct.DirectLinks
import cc.ninevibe.transport.DirectLink
import cc.ninevibe.transport.HostConnection

/** What the direct connection needs from the platform: the WebRTC links, and word of a change of network. */
interface DirectSupport {
    /** One attempt over `relay`, whose computer answers with the pinned key `hostEd25519`. */
    fun makeLink(relay: HostConnection, hostEd25519: String): DirectLink
    /** Calls `onChange` (on any thread) when the way out of the phone changes; the result stops watching. */
    fun watchNetwork(onChange: () -> Unit): () -> Unit
}

class AndroidDirectSupport(context: Context) : DirectSupport {
    private val context = context.applicationContext
    private val links = DirectLinks(this.context)

    override fun makeLink(relay: HostConnection, hostEd25519: String) = links.make(relay, hostEd25519)

    override fun watchNetwork(onChange: () -> Unit): () -> Unit {
        val manager = context.getSystemService(ConnectivityManager::class.java) ?: return {}
        val callback = NetworkRoute(onChange)
        try { manager.registerDefaultNetworkCallback(callback) } catch (_: RuntimeException) { return {} }
        return { try { manager.unregisterNetworkCallback(callback) } catch (_: IllegalArgumentException) {} }
    }
}

/** Wi-Fi to mobile data, or one Wi-Fi to another: the way out of the phone (network, interface and gateways) is not the one it was. */
internal class NetworkRoute(private val onChange: () -> Unit) : ConnectivityManager.NetworkCallback() {
    private var route: String? = null

    override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
        val gateways = linkProperties.routes.filter { it.hasGateway() }.mapNotNull { it.gateway?.hostAddress }.sorted()
        update("${network.networkHandle} ${linkProperties.interfaceName} $gateways")
    }

    override fun onLost(network: Network) = update("none")

    private fun update(now: String) {
        val before = synchronized(this) { route.also { route = now } }
        if (before != null && before != now) onChange()
    }
}
