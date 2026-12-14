package cc.ninevibe.transport

import cc.ninevibe.protocol.Hex
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.async
import kotlinx.coroutines.supervisorScope
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicReference

/** A link by the ordinary way (ICE with STUN); it also tells which addresses and ports the network showed of this device. */
interface OrdinaryLink : DirectLink {
    val publicSeen: PublicAddresses
}

/**
 * A direct link by whatever works: the ordinary one first, and from a network where that cannot work a hole punch
 * (shared/protocol.md 1b). Port of the iOS `PunchingLink`.
 */
class PunchingLink(
    private val ordinary: OrdinaryLink,
    private val canPunch: () -> Boolean,
    /** Finds a pair of ports and returns the link that will run over it. */
    private val meet: suspend (PublicAddresses) -> DirectLink,
) : DirectLink {
    override val path: DirectPath? get() = link.path
    override val isUsable: Boolean get() = !isClosed && link.isUsable
    override var onClosed: (() -> Unit)? = null
        set(value) { field = value; link.onClosed = value }

    @Volatile private var link: DirectLink = ordinary
    private var meeting: Deferred<DirectLink>? = null
    @Volatile private var isClosed = false

    override suspend fun open(): HostEndpoint {
        try {
            return ordinary.open()
        } catch (e: DirectFailure.NotOpened) {
            if (isClosed || !ordinary.publicSeen.isHard || !canPunch()) throw e
            try { return openPunched() } catch (second: CancellationException) { throw second } catch (second: Exception) {
                throw if (!isClosed && isFinal(second)) DirectLinkUnlikely() else second
            }
        }
    }

    private suspend fun openPunched(): HostEndpoint {
        val seen = ordinary.publicSeen
        // A link that was made but not handed on (the caller was cancelled, or this one closed) is closed in the finally below.
        val unclaimed = AtomicReference<DirectLink?>(null)
        try {
            // A failure of the meeting is the answer of this call, and must not take the caller's scope with it.
            val over = try {
                supervisorScope {
                    val job = async {
                        var found: DirectLink? = null
                        repeat(PUNCH_ROUNDS - 1) {
                            if (found == null) try { found = meet(seen) } catch (_: HolePunch.Failure.NotMet) {}
                        }
                        val link = found ?: meet(seen)
                        unclaimed.set(link)
                        if (isClosed) throw DirectFailure.Closed
                        link
                    }
                    meeting = job
                    job.await()
                }
            } catch (e: CancellationException) { if (isClosed) throw DirectFailure.Closed else throw e }
            unclaimed.set(null)
            if (isClosed) { over.close(); throw DirectFailure.Closed }
            over.onClosed = onClosed
            link = over
            try { return over.open() } catch (e: Throwable) { over.close(); throw e }
        } finally {
            unclaimed.getAndSet(null)?.close()
        }
    }

    override fun close() {
        if (isClosed) return
        isClosed = true
        onClosed = null
        meeting?.cancel()
        link.close()
    }

    companion object {
        /** The computer has tried all its ports after about 4 s. */
        const val PUNCH_TIMEOUT = 6.0
        /** Chance decides whether two ports meet, so a second time at once, with other ports. */
        const val PUNCH_ROUNDS = 2
        /** What the computer accepts (host/lib/transportConstants.js). */
        const val MAX_ADDRESSES = 2
        const val MAX_PORTS = 8

        /** The two networks are the reason, and not a relay that was gone or a computer that was busy. */
        internal fun isFinal(error: Throwable): Boolean = when (error) {
            is HolePunch.Failure.NotMet, DirectFailure.NotOpened -> true
            is DirectFailure.Refused -> error.reason == "hard NAT"
            else -> false
        }

        /**
         * Asks the computer for a port (`direct:punch`), meets it there and returns the link that runs over the pair, made by
         * `makeLink(id, punched)`. The same `id` goes into the `direct:offer` that link sends.
         */
        suspend fun meet(relay: HostConnection, seen: PublicAddresses, makeLink: (id: String, punched: PunchedPath) -> DirectLink): DirectLink {
            val id = DirectIds.fresh()
            try {
                val request = mapOf("v" to 1, "id" to id, "addresses" to seen.addresses.takeLast(MAX_ADDRESSES), "ports" to seen.ports.takeLast(MAX_PORTS))
                val reply = relay.request("direct:punch", request, DirectTiming.ANSWER_TIMEOUT_MS) as? JSONObject ?: throw HostError.Timeout
                val address = reply.opt("address") as? String
                val port = (reply.opt("port") as? Number)?.toInt()
                val token = (reply.opt("token") as? String)?.let { Hex.decode(it) }
                if (reply.opt("success") != true || address == null || port == null || port !in 1..65535 || token == null) {
                    throw DirectFailure.Refused(reply.opt("error") as? String ?: "")
                }
                val socket = HolePunch().meet(address, port, token, PUNCH_TIMEOUT)
                // Sockets are opened off the caller's thread (on a phone it is the main one).
                var made: PunchedPath? = null
                val punched = try { withContext(Dispatchers.IO) { PunchedPath.open(socket).also { made = it } } } catch (e: CancellationException) {
                    made?.close() ?: socket.close()
                    throw e
                } ?: throw DirectFailure.Library
                return makeLink(id, punched)
            } catch (e: Throwable) {
                // The computer would otherwise go on for a while.
                try { relay.send("direct:close", mapOf("id" to id)) } catch (_: HostError) {}
                throw e
            }
        }
    }
}

/** Times shared by the links (iOS `WebRTCLink`). */
object DirectTiming {
    const val ANSWER_TIMEOUT_MS = 10_000L
    const val LINK_TIMEOUT = 12.0
    /** A network that gives every destination another port: what works there works soon, and the rest of the time is for a hole punch. */
    const val HARD_NETWORK_TIMEOUT = 1.2
    /** How often the computer is told what got lost on the way, for its log. */
    const val REPORT_INTERVAL = 10.0
}
