package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Keeps a second, direct connection to the computer next to the one through the relay, for as long as somebody wants it.
 * The relay connection is only needed to set it up. When it cannot be made or breaks, the owner goes on over the relay and this
 * tries again: after growing pauses, at once on a new relay connection, and after a change of network.
 * Port of the iOS `DirectRoute`. Everything runs on the thread of [scope] (the main thread); callbacks from other threads hop to it.
 */
class DirectRoute(
    private val scope: CoroutineScope,
    private val relay: () -> HostConnection?,
    private val makeLink: (HostConnection) -> DirectLink,
    private val makeConnection: suspend (HostEndpoint) -> HostConnection,
    private val timing: Timing = Timing(),
    private val clock: () -> Double = { System.nanoTime() / 1e9 },
    private val sleep: suspend (Double) -> Unit = { delay((it * 1000).toLong()) },
) {
    class Timing(
        /** Pauses after the first, second, ... failure in a row; the last one repeats. Long, because on a phone network every attempt
         *  makes the picture over the relay stall, and one that failed four times fails again until the network is another. */
        val retryDelays: List<Double> = listOf(5.0, 15.0, 60.0, 900.0),
        /** A direct connection that lasted this long was a good one: its end does not count as one more failure. */
        val goodAfter: Double = 30.0,
        /** A change of network arrives as several messages, and the new one needs a moment. */
        val networkSettle: Double = 0.7,
        val admitTimeoutMs: Long = 10_000,
        /** How often a replaced connection that is still in use is looked at. */
        val retireCheck: Double = 0.3,
    )

    private class Retiring(val link: DirectLink, val connection: HostConnection, val job: Job)

    /** Admitted, or null: use the relay. */
    var connection: HostConnection? = null
        private set
    val path: DirectPath? get() = if (connection == null) null else link?.path
    /** [connection] is another one, or gone. */
    var onChange: (() -> Unit)? = null
    /** The owner still works over this connection (a drag that must not be torn apart). One that was replaced is closed after that. */
    var isInUse: (HostConnection) -> Boolean = { false }

    private var link: DirectLink? = null
    private var connectedAt = 0.0
    private var failures = 0
    private var attempt: Job? = null
    private var attemptRelay: HostConnection? = null
    private var attemptLink: DirectLink? = null
    private var attemptConnection: HostConnection? = null
    private val retiring = mutableListOf<Retiring>()
    /** The network changed since [connection] was made: it may be dead, or not the best way any more. */
    private var outdated = false

    var isWanted = false
        set(value) {
            if (field == value) return
            field = value
            if (value) begin(0.0) else end()
        }

    /** The relay connection is there (again), or the host has just said what it can do. */
    fun relayReady() {
        if (!isWanted || !(connection == null || outdated)) return
        // An attempt over this very connection goes on, and so does a pause after one that failed.
        if (attempt != null && attemptRelay === relay()) return
        begin(0.0)
    }

    fun networkChanged() {
        if (!isWanted) return
        failures = 0
        outdated = connection != null
        begin(timing.networkSettle)
    }

    private fun end() {
        cancelAttempt()
        failures = 0
        outdated = false
        for (old in retiring.toList()) { old.job.cancel(); close(old.link, old.connection) }
        retiring.clear()
        drop()
    }

    private fun close(link: DirectLink, connection: HostConnection) {
        link.onClosed = null
        connection.close()
        link.close()
    }

    private fun drop() {
        val oldLink = link ?: return
        val old = connection ?: return
        link = null
        connection = null
        close(oldLink, old)
        onChange?.invoke()
    }

    private fun cancelAttempt() {
        attempt?.cancel()
        attempt = null
        attemptRelay = null
        val (l, c) = attemptLink to attemptConnection
        attemptLink = null
        attemptConnection = null
        c?.close()
        l?.close()
    }

    private fun begin(after: Double) {
        cancelAttempt()
        attemptRelay = relay()
        attempt = scope.launch {
            if (after > 0) sleep(after)
            dial()
        }
    }

    private suspend fun dial() {
        // Without a relay connection, or with a host that does not know this yet: `relayReady` starts again.
        val relay = relay()
        if (relay == null || relay.state != HostConnection.State.Admitted || relay.lastServerInfo?.supportsDirect != true) {
            attempt = null
            attemptRelay = null
            return
        }
        attemptRelay = relay
        val link = makeLink(relay)
        attemptLink = link
        try {
            val conn = makeConnection(link.open())
            if (attemptLink !== link) { conn.close(); return }
            attemptConnection = conn
            conn.open(timing.admitTimeoutMs)
            if (attemptLink !== link) return
            // It can have ended between being admitted and this line, and nobody would be told any more.
            if (conn.state != HostConnection.State.Admitted || !link.isUsable) throw HostError.ConnectionLost("")
            adopt(link, conn)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (attemptLink !== link) return        // cancelled: a newer attempt, or nobody wants it any more
            cancelAttempt()
            // Chance decides whether a hole punch works, so once more, and then rarely.
            if (e is DirectLinkUnlikely) failures = maxOf(failures, timing.retryDelays.size - 2)
            retryLater()
        }
    }

    private fun adopt(newLink: DirectLink, conn: HostConnection) {
        attempt = null
        attemptRelay = null
        attemptLink = null
        attemptConnection = null
        val oldLink = link
        val old = connection
        link = newLink
        connection = conn
        connectedAt = clock()
        outdated = false
        newLink.onClosed = { scope.launch { lost(newLink) } }
        conn.onClosed { scope.launch { lost(newLink) } }
        // `onClosed` is not told of an end that came first: look again on the wire thread, after it was registered.
        conn.post { if (conn.state != HostConnection.State.Admitted) scope.launch { lost(newLink) } }
        onChange?.invoke()                      // the owner moves over while the old one still carries its goodbye
        if (oldLink != null && old != null) retire(oldLink, old)
    }

    private fun retire(oldLink: DirectLink, old: HostConnection) {
        if (!isInUse(old) || old.state != HostConnection.State.Admitted) return close(oldLink, old)
        oldLink.onClosed = { old.close() }
        val job = scope.launch {
            while (isInUse(old) && old.state == HostConnection.State.Admitted) sleep(timing.retireCheck)
            val wasInUse = isInUse(old)
            retiring.removeAll { it.connection === old }
            close(oldLink, old)
            if (wasInUse) onChange?.invoke()    // it broke under the owner, who has to move now
        }
        retiring += Retiring(oldLink, old, job)
    }

    private fun lost(dead: DirectLink) {
        if (link !== dead) return
        if (clock() - connectedAt >= timing.goodAfter) failures = 0
        drop()
        // A change of network has already started the next one.
        if (isWanted && attempt == null) retryLater()
    }

    private fun retryLater() {
        val delay = timing.retryDelays[minOf(failures, timing.retryDelays.size - 1)]
        failures++
        begin(delay)
    }
}
