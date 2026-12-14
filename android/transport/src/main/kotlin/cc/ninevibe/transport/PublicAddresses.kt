package cc.ninevibe.transport

import java.net.DatagramSocket
import java.net.InetAddress

/**
 * This device's public IPv4 addresses on the network its packets go out of, read from the addresses the WebRTC library found.
 * Not thread-safe: the owner calls it from one thread.
 */
class PublicAddresses(
    /** This device's own address there. A phone on Wi-Fi asks through the phone network too, which says nothing about the Wi-Fi. */
    val own: String,
) {
    private val found = mutableListOf<String>()
    private val seenPorts = mutableListOf<Int>()
    private val portsOfOwn = mutableMapOf<String, MutableSet<Int>>()

    val addresses: List<String> get() = found
    val ports: List<Int> get() = seenPorts
    /** The network gave one port of this device several public ones: one per destination. */
    var isHard = false
        private set

    fun add(candidate: String) {
        // candidate:<foundation> <component> udp <priority> <address> <port> typ srflx raddr <own address> rport <own port> ...
        val parts = candidate.split(' ').filter { it.isNotEmpty() }
        if (parts.size < 12 || parts[6] != "typ" || parts[7] != "srflx" || parts[9] != own || parts[4].contains(':')) return
        val port = parts[5].toIntOrNull() ?: return
        if (parts[4] !in found) found += parts[4]
        if (port !in seenPorts) seenPorts += port
        portsOfOwn.getOrPut(parts[11]) { mutableSetOf() }.add(port)
        isHard = portsOfOwn.values.any { it.size > 1 }
    }

    /** What is known now, for a reader on another thread. */
    fun copy(): PublicAddresses = PublicAddresses(own).also {
        it.found += found; it.seenPorts += seenPorts; it.isHard = isHard
        portsOfOwn.forEach { (k, v) -> it.portsOfOwn[k] = v.toMutableSet() }
    }

    override fun equals(other: Any?) = other is PublicAddresses && other.own == own && other.found == found && other.seenPorts == seenPorts &&
        other.isHard == isHard && other.portsOfOwn == portsOfOwn
    override fun hashCode() = own.hashCode() * 31 + found.hashCode()
    override fun toString() = "PublicAddresses(own=$own, addresses=$found, ports=$seenPorts, hard=$isHard)"

    companion object {
        /** The address a connection to the internet starts from. Nothing is sent. */
        fun defaultOwn(): String = try {
            DatagramSocket().use { s ->
                s.connect(InetAddress.getByName("1.1.1.1"), 53)
                s.localAddress?.takeIf { !it.isAnyLocalAddress }?.hostAddress ?: ""
            }
        } catch (_: Exception) { "" }
    }
}
