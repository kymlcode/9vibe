package cc.ninevibe.direct

import android.content.Context
import cc.ninevibe.protocol.DirectAnswer
import cc.ninevibe.transport.ChannelStream
import cc.ninevibe.transport.DirectFailure
import cc.ninevibe.transport.DirectIds
import cc.ninevibe.transport.DirectPath
import cc.ninevibe.transport.DirectTiming
import cc.ninevibe.transport.HostConnection
import cc.ninevibe.transport.HostEndpoint
import cc.ninevibe.transport.HostError
import cc.ninevibe.transport.LibraryGate
import cc.ninevibe.transport.LocalBridge
import cc.ninevibe.transport.OrdinaryLink
import cc.ninevibe.transport.PublicAddresses
import cc.ninevibe.transport.PunchedPath
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import org.webrtc.DataChannel
import org.webrtc.IceCandidate
import org.webrtc.MediaConstraints
import org.webrtc.MediaStream
import org.webrtc.PeerConnection
import org.webrtc.RTCStatsReport
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import java.net.URI
import java.util.concurrent.TimeUnit

/**
 * A direct connection to the computer, made with the help of the connection through the relay (port of the iOS `WebRTCLink`).
 *
 * Offer, answer and addresses go over `relay`, which the computer has already admitted. The computer signs its answer with the key
 * this device pinned when it was paired, so a relay in the middle cannot put itself between the two. Over the link the ordinary
 * [HostConnection] runs, with its own proof of the key.
 */
class WebRTCLink internal constructor(
    private val context: Context,
    private val relay: HostConnection,
    private val hostEd25519: String,
    private val stunServers: List<String>,
    /** This device's own address on the network that matters; null: found when the link opens (a socket call, so off the main thread). */
    own: String?,
    /** Not null: run over this pair of ports, found with the id of this link, and over nothing else. */
    private val punched: PunchedPath?,
    private val id: String,
) : OrdinaryLink {
    constructor(context: Context, relay: HostConnection, hostEd25519: String) :
        this(context, relay, hostEd25519, STUN_SERVERS, null, null, DirectIds.fresh())

    @Volatile override var path: DirectPath? = null
        private set
    @Volatile override var onClosed: (() -> Unit)? = null
    /** A copy: the library goes on adding to the original. */
    override val publicSeen: PublicAddresses get() = synchronized(lock) { seen.copy() }
    override val isUsable: Boolean get() = !isClosed && bridge != null

    private val lock = Any()
    private var seen = PublicAddresses(own ?: "")
    private val ownKnown = own != null
    private val queue = LocalBridge.newQueue()
    /** Every call into the library, and its disposal, run one after another on `queue`; none is made after the disposal. */
    private val gate = LibraryGate(queue)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var peer: PeerConnection? = null
    @Volatile private var bridge: LocalBridge? = null
    private var iceSubscription: HostConnection.Subscription? = null
    @Volatile private var isOpen = false
    @Volatile private var isClosed = false
    private var opened: CompletableDeferred<Unit>? = null
    /** Null once they may be sent. */
    private var ownCandidates: MutableList<IceCandidate>? = mutableListOf()
    /** Null once the answer is set. */
    private var theirCandidates: MutableList<IceCandidate>? = mutableListOf()

    override suspend fun open(): HostEndpoint = try { connect() } catch (e: Throwable) { close(); throw e }

    private suspend fun connect(): HostEndpoint {
        synchronized(lock) { if (peer != null || isClosed) throw DirectFailure.Closed }
        val config = PeerConnection.RTCConfiguration(
            if (stunServers.isEmpty()) emptyList() else listOf(PeerConnection.IceServer.builder(stunServers).createIceServer()),
        ).apply {
            sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
            tcpCandidatePolicy = PeerConnection.TcpCandidatePolicy.DISABLED
            iceConnectionReceivingTimeout = QUIET_MS
            iceUnwritableTimeMs = UNANSWERED_MS
            iceUnwritableMinChecks = 3
        }
        // Loading the library, and any socket call, are not for the main thread.
        val peer = withContext(Dispatchers.IO) {
            if (!ownKnown) { val own = PublicAddresses.defaultOwn(); synchronized(lock) { seen = PublicAddresses(own) } }
            val factory = if (punched == null) RtcLibrary.ordinary(context) else RtcLibrary.loopback(context)
            factory.createPeerConnection(config, Events()) ?: throw DirectFailure.Library
        }
        synchronized(lock) { if (isClosed) { peer.dispose(); throw DirectFailure.Closed }; this.peer = peer }
        val channel = gate.call<DataChannel> { d -> peer.createDataChannel("stream", DataChannel.Init())?.let { d.complete(it) } ?: d.completeExceptionally(DirectFailure.Library) }
        // The offer needs a channel; the first connection of the socket library takes it.
        val port = RtcChannel(channel)
        val first = ChannelStream(port, queue) { channelOpened() }
        port.attach(first)
        if (punched == null) iceSubscription = relay.on("direct:ice") { items -> heard(items) }

        val offer = offer(peer)
        check()
        setLocal(peer, offer)
        check()
        val answer = exchange(offer.description)
        check()
        setRemote(peer, SessionDescription(SessionDescription.Type.ANSWER, answer))
        check()
        val waiting = synchronized(lock) { theirCandidates.orEmpty().also { theirCandidates = null } }
        waiting.forEach(::add)
        // The library is told that the computer is at the loopback port of the punched pair.
        punched?.let { add(IceCandidate("0", 0, "candidate:1 1 udp 2122260223 ${PunchedPath.ADDRESS} ${it.port} typ host")) }
        untilOpen()
        path = if (punched == null) selectedPath(peer) else DirectPath.Internet
        check()

        var unused: ChannelStream? = first
        val bridge = LocalBridge(queue) {
            // On the bridge's queue.
            unused?.also { unused = null } ?: newStream(peer)
        }
        bridge.onFailed = { broke() }
        this.bridge = bridge
        val bridgePort = withContext(Dispatchers.IO) { bridge.start() }
        check()
        if (punched != null) report(punched)
        return HostEndpoint(URI("http://127.0.0.1:$bridgePort"), extraHeaders = mapOf(LocalBridge.HEADER to bridge.token))
    }

    /** On the queue (the bridge's), so it cannot overlap the disposal; after that it makes nothing. */
    private fun newStream(peer: PeerConnection): ChannelStream? {
        if (gate.isClosed) return null
        val channel = peer.createDataChannel("stream", DataChannel.Init()) ?: return null
        val port = RtcChannel(channel)
        return ChannelStream(port, queue).also { port.attach(it) }
    }

    private fun report(punched: PunchedPath) {
        scope.launch {
            while (true) {
                delay((DirectTiming.REPORT_INTERVAL * 1000).toLong())
                val counts = punched.takeCounts() ?: continue
                try { relay.send("direct:stats", mapOf("id" to id, "received" to counts.received, "lost" to counts.lost)) } catch (_: HostError) {}
            }
        }
    }

    private fun check() { if (isClosed) throw DirectFailure.Closed }

    /** Sends the offer, then what was found so far, and returns the computer's answer once its signature is right. */
    private suspend fun exchange(sdp: String): String {
        val reply = CompletableDeferred<Any?>()
        gate.track(reply)
        val dict = try {
            relay.requestAsync("direct:offer", mapOf("v" to 1, "id" to id, "sdp" to sdp), DirectTiming.ANSWER_TIMEOUT_MS) { reply.complete(it) }
            val found = synchronized(lock) { ownCandidates.orEmpty().also { ownCandidates = null } }
            found.forEach(::send)
            reply.await() as? JSONObject ?: throw HostError.Timeout
        } finally { gate.untrack(reply) }
        val answer = dict.opt("sdp") as? String
        val sig = dict.opt("sig") as? String
        if (dict.opt("success") != true || answer == null || sig == null) throw DirectFailure.Refused(dict.opt("error") as? String ?: "")
        if (!DirectAnswer.isSigned(sdp, answer, sig, hostEd25519)) throw DirectFailure.BadSignature
        return answer
    }

    // addresses

    private fun found(candidate: IceCandidate) {
        val outgoing = synchronized(lock) {
            seen.add(candidate.sdp)
            if (punched != null) return          // the computer knows where the pair is
            val list = ownCandidates
            if (list != null) { list += candidate; false } else true
        }
        if (outgoing) send(candidate)
    }

    private fun send(candidate: IceCandidate) {
        if (isClosed || candidate.sdp.isEmpty()) return
        // The relay connection may be gone already; the link then works with what was sent before.
        try { relay.send("direct:ice", mapOf("id" to id, "candidate" to candidate.sdp, "mid" to (candidate.sdpMid ?: "0"))) } catch (_: HostError) {}
    }

    private fun heard(items: List<Any?>) {
        val data = items.firstOrNull() as? JSONObject ?: return
        if (isClosed || data.opt("id") != id) return
        val sdp = data.opt("candidate") as? String ?: return
        val candidate = IceCandidate(data.opt("mid") as? String ?: "0", 0, sdp)
        val ready = synchronized(lock) { val list = theirCandidates; if (list != null) { list += candidate; false } else true }
        if (ready) add(candidate)
    }

    private fun add(candidate: IceCandidate) {
        // One address that cannot be used leaves the others.
        gate.run {
            val peer = synchronized(lock) { peer } ?: return@run
            try { peer.addIceCandidate(candidate) } catch (_: Exception) {}
        }
    }

    // state

    private suspend fun untilOpen() {
        val done = synchronized(lock) {
            if (isOpen) return
            if (isClosed) throw DirectFailure.Closed
            CompletableDeferred<Unit>().also { opened = it }
        }
        coroutineScope {
            val timer = launch {
                val start = System.nanoTime()
                // What the network is like may be known only later, when a STUN server is slow.
                while (true) {
                    val waited = (System.nanoTime() - start) / 1e9
                    val hopeless = publicSeen.isHard && relay.lastServerInfo?.supportsPunch == true
                    if (waited >= (if (hopeless) DirectTiming.HARD_NETWORK_TIMEOUT else DirectTiming.LINK_TIMEOUT)) break
                    delay(100)
                }
                finishOpening(DirectFailure.NotOpened)
            }
            try { done.await() } finally { timer.cancel() }
        }
    }

    private fun finishOpening(failure: Throwable?) {
        val d = synchronized(lock) { opened.also { opened = null } } ?: return
        if (failure == null) d.complete(Unit) else d.completeExceptionally(failure)
    }

    private fun channelOpened() {
        isOpen = true
        finishOpening(null)
    }

    private fun stateChanged(state: PeerConnection.PeerConnectionState) {
        when (state) {
            // "Disconnected" may heal, but the relay works now: go there, and make a new link.
            PeerConnection.PeerConnectionState.DISCONNECTED -> if (isOpen) broke()
            PeerConnection.PeerConnectionState.FAILED, PeerConnection.PeerConnectionState.CLOSED -> broke()
            else -> {}
        }
    }

    private fun broke() {
        if (isClosed) return
        val tell = onClosed
        close()
        tell?.invoke()
    }

    override fun close() {
        val old: PeerConnection?
        synchronized(lock) {
            if (isClosed) return
            isClosed = true
            old = peer
            peer = null
        }
        onClosed = null
        iceSubscription?.cancel()
        scope.cancel()
        finishOpening(DirectFailure.Closed)
        bridge?.stop()
        bridge = null
        if (old != null || punched != null) {
            // The computer would otherwise keep an attempt that was given up for a while.
            try { relay.send("direct:close", mapOf("id" to id)) } catch (_: HostError) {}
        }
        // Waits that are still open fail now. The disposal comes after the bridge has let its streams go and after every call that
        // began; closing waits for the library's threads, so it is not on the caller's.
        gate.close {
            try { old?.close(); old?.dispose() } catch (_: Exception) {}
            // The goodbye still goes through the pair.
            queue.schedule({ punched?.close(); queue.shutdown() }, 200, TimeUnit.MILLISECONDS)
        }
    }

    private suspend fun selectedPath(peer: PeerConnection): DirectPath? {
        val report = withTimeoutOrNull(STATS_TIMEOUT_MS) {
            gate.call<RTCStatsReport> { d -> peer.getStats { r -> d.complete(r) } }
        } ?: return null
        val all = report.statsMap
        fun text(id: String?, key: String): String? = id?.let { all[it]?.members?.get(key) as? String }
        val transport = all.values.firstOrNull { it.type == "transport" } ?: return null
        val pair = transport.members["selectedCandidatePairId"] as? String
        fun address(end: String): String? = text(text(pair, end), "address") ?: text(text(pair, end), "ip")
        val remote = address("remoteCandidateId") ?: return null
        return DirectPath.between(address("localCandidateId") ?: "", remote)
    }

    // library plumbing

    private suspend fun offer(peer: PeerConnection): SessionDescription = gate.call { d ->
        peer.createOffer(object : SdpObserver {
            override fun onCreateSuccess(sdp: SessionDescription) { d.complete(sdp) }
            override fun onCreateFailure(error: String?) { d.completeExceptionally(DirectFailure.Library) }
            override fun onSetSuccess() {}
            override fun onSetFailure(error: String?) {}
        }, MediaConstraints())
    }

    private suspend fun setLocal(peer: PeerConnection, sdp: SessionDescription) = gate.call<Unit> { d -> peer.setLocalDescription(setObserver(d), sdp) }

    private suspend fun setRemote(peer: PeerConnection, sdp: SessionDescription) = gate.call<Unit> { d -> peer.setRemoteDescription(setObserver(d), sdp) }

    private fun setObserver(d: CompletableDeferred<Unit>) = object : SdpObserver {
        override fun onCreateSuccess(sdp: SessionDescription) {}
        override fun onCreateFailure(error: String?) {}
        override fun onSetSuccess() { d.complete(Unit) }
        override fun onSetFailure(error: String?) { d.completeExceptionally(DirectFailure.Library) }
    }

    /** The library calls from its own threads. */
    private inner class Events : PeerConnection.Observer {
        override fun onConnectionChange(newState: PeerConnection.PeerConnectionState) = stateChanged(newState)
        override fun onIceCandidate(candidate: IceCandidate) = found(candidate)
        override fun onSignalingChange(newState: PeerConnection.SignalingState) {}
        override fun onIceConnectionChange(newState: PeerConnection.IceConnectionState) {}
        override fun onIceConnectionReceivingChange(receiving: Boolean) {}
        override fun onIceGatheringChange(newState: PeerConnection.IceGatheringState) {}
        override fun onIceCandidatesRemoved(candidates: Array<out IceCandidate>) {}
        override fun onAddStream(stream: MediaStream) {}
        override fun onRemoveStream(stream: MediaStream) {}
        override fun onDataChannel(dataChannel: DataChannel) {}
        override fun onRenegotiationNeeded() {}
    }

    companion object {
        /** Asked together. The first three answer quickly from mainland China. Must not need more than the address of this device. */
        val STUN_SERVERS = listOf(
            "stun:stun.miwifi.com:3478", "stun:stun.chat.bilibili.com:3478", "stun:stun.hitv.com:3478",
            "stun:stun.cloudflare.com:3478", "stun:stun.l.google.com:19302",
        )
        /** After this long without a packet the library asks often instead of every 2.5 s... */
        private const val QUIET_MS = 1500
        /** ...and when its questions stay unanswered for this long, the link is dead. */
        private const val UNANSWERED_MS = 2000
        private const val STATS_TIMEOUT_MS = 3000L
    }
}
