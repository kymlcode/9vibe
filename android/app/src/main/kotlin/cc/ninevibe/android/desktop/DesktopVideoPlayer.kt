package cc.ninevibe.android.desktop

import android.graphics.SurfaceTexture
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.view.Surface
import cc.ninevibe.transport.DesktopVideoPacket
import java.nio.ByteBuffer

/**
 * Decodes the computer's screen in hardware (MediaCodec) onto a Surface; the Android side of the iOS
 * `DesktopVideoPlayer`. Works on its own thread. Which pictures may be decoded (order, key frames) is decided by
 * `RemoteDesktopSession`; everything that arrives here is meant to be decoded, and every picture is reported back
 * exactly once, as shown or as failed, so the host's flow control never stalls.
 *
 * Without a view (screen not attached) it decodes into an invisible surface, so the stream keeps its acks.
 */
class DesktopVideoPlayer {
    data class Shown(val sequence: Long, val decodeMs: Double, val region: DesktopVideoPacket.Region?)

    /** Called on the decoding thread, in order. */
    var onShown: ((Shown) -> Unit)? = null
    var onFailed: ((Long) -> Unit)? = null

    private val thread = HandlerThread("desktop-video").apply { start() }
    private val handler = Handler(thread.looper)
    private val idleTexture = SurfaceTexture(false).apply { setDefaultBufferSize(16, 16) }
    private val idleSurface = Surface(idleTexture)
    private var viewSurface: Surface? = null

    private var codec: MediaCodec? = null
    private var codecType: DesktopVideoPacket.Codec? = null
    private var parameterSets: List<ByteArray> = emptyList()
    private var broken = true
    private val freeInputs = ArrayDeque<Int>()
    private val waiting = ArrayDeque<DesktopVideoPacket>()
    private class InFlight(val packet: DesktopVideoPacket, val queuedAt: Long)
    private val inFlight = HashMap<Long, InFlight>()

    /** The view's surface, or null when it went away. */
    /** Synchronous, so that a surface going away is no longer drawn into when this returns. */
    fun setSurface(surface: Surface?) {
        val done = java.util.concurrent.CountDownLatch(1)
        handler.post {
            viewSurface = surface
            codec?.let { c -> try { c.setOutputSurface(surface ?: idleSurface) } catch (_: Exception) { broken = true; flushFailed(); endCodec() } }
            done.countDown()
        }
        done.await(500, java.util.concurrent.TimeUnit.MILLISECONDS)
    }

    private val queued = java.util.concurrent.atomic.AtomicInteger(0)

    fun play(packet: DesktopVideoPacket) {
        // A host that ignores acks must not fill the phone's memory: answer what does not fit as failed.
        if (queued.incrementAndGet() > MAX_QUEUED) { queued.decrementAndGet(); onFailed?.invoke(packet.sequence); return }
        handler.post { queued.decrementAndGet(); decode(packet) }
    }

    /** Forget the picture: what comes next belongs to another screen. `silent` when the host already left video. */
    fun reset(silent: Boolean = false) = handler.post {
        broken = true
        if (silent) { inFlight.clear(); waiting.clear() } else flushFailed()
        endCodec()
    }

    /** Pictures the decoder kept without showing are answered as failed after a while, so the host's window moves. */
    private val sweep = object : Runnable {
        override fun run() {
            val limit = SystemClock.elapsedRealtimeNanos() - STALE_NANOS
            inFlight.entries.filter { it.value.queuedAt < limit }.map { it.key }.forEach { inFlight.remove(it); onFailed?.invoke(it) }
            handler.postDelayed(this, 500)
        }
    }
    init { handler.postDelayed(sweep, 500) }

    fun release() = handler.post {
        handler.removeCallbacks(sweep)
        flushFailed()
        endCodec()
        idleSurface.release(); idleTexture.release()
        thread.quitSafely()
    }

    private fun decode(packet: DesktopVideoPacket) {
        if (!packet.isKey && (broken || codec == null)) { onFailed?.invoke(packet.sequence); return }
        if (packet.isKey && (codec == null || codecType != packet.codec || !sameSets(packet.parameterSets))) {
            endCodec()
            if (!startCodec(packet)) { broken = true; onFailed?.invoke(packet.sequence); return }
        }
        if (waiting.size >= MAX_QUEUED) { onFailed?.invoke(packet.sequence); return }
        waiting.addLast(packet)
        feed()
    }

    private fun sameSets(sets: List<ByteArray>) = sets.size == parameterSets.size && sets.indices.all { sets[it].contentEquals(parameterSets[it]) }

    private fun startCodec(packet: DesktopVideoPacket): Boolean {
        val mime = mimeOf(packet.codec)
        val format = MediaFormat.createVideoFormat(mime, packet.width, packet.height)
        val sets = packet.parameterSets.map(DesktopVideoPacket::withStartCode)
        if (packet.codec == DesktopVideoPacket.Codec.H264 && sets.size >= 2) {
            format.setByteBuffer("csd-0", ByteBuffer.wrap(sets[0]))
            format.setByteBuffer("csd-1", ByteBuffer.wrap(sets.drop(1).fold(ByteArray(0)) { a, b -> a + b }))
        } else {
            format.setByteBuffer("csd-0", ByteBuffer.wrap(sets.fold(ByteArray(0)) { a, b -> a + b }))
        }
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 4 * 1024 * 1024)
        format.setInteger(MediaFormat.KEY_PRIORITY, 0)
        if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
        return try {
            val c = MediaCodec.createDecoderByType(mime)
            c.setCallback(callback, handler)
            c.configure(format, viewSurface ?: idleSurface, null, 0)
            c.start()
            codec = c
            codecType = packet.codec
            parameterSets = packet.parameterSets
            broken = false
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun feed() {
        val c = codec ?: return
        while (freeInputs.isNotEmpty() && waiting.isNotEmpty()) {
            val index = freeInputs.removeFirst()
            val packet = waiting.removeFirst()
            try {
                val buffer = c.getInputBuffer(index) ?: throw IllegalStateException("no input buffer")
                val data = packet.annexB()
                if (data.size > buffer.capacity()) throw IllegalStateException("picture too large")
                buffer.clear(); buffer.put(data)
                inFlight[packet.sequence] = InFlight(packet, SystemClock.elapsedRealtimeNanos())
                c.queueInputBuffer(index, 0, data.size, packet.sequence, if (packet.isKey) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
            } catch (_: Exception) {
                broken = true
                onFailed?.invoke(packet.sequence)
                flushFailed()
                endCodec()
                return
            }
        }
    }

    private val callback = object : MediaCodec.Callback() {
        override fun onInputBufferAvailable(c: MediaCodec, index: Int) {
            if (c !== codec) return
            freeInputs.addLast(index)
            feed()
        }

        override fun onOutputBufferAvailable(c: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
            if (c !== codec) return
            val sequence = info.presentationTimeUs
            // Pictures queued before this one that the decoder skipped are reported as failed (by queue time, so a
            // wrapping sequence number does not matter): the host is waiting for an answer.
            val sent = inFlight.remove(sequence)
            if (sent != null) inFlight.entries.filter { it.value.queuedAt < sent.queuedAt }.map { it.key }
                .forEach { inFlight.remove(it); onFailed?.invoke(it) }
            val render = info.size > 0 || info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM == 0
            try { c.releaseOutputBuffer(index, render) } catch (_: Exception) {}
            if (sent != null) {
                val ms = (SystemClock.elapsedRealtimeNanos() - sent.queuedAt) / 1e6
                onShown?.invoke(Shown(sequence, ms, sent.packet.region))
            }
        }

        override fun onError(c: MediaCodec, e: MediaCodec.CodecException) {
            if (c !== codec) return
            broken = true
            flushFailed()
            endCodec()
        }

        override fun onOutputFormatChanged(c: MediaCodec, format: MediaFormat) {}
    }

    /** Every picture still inside the decoder or waiting for it is answered as failed. */
    private fun flushFailed() {
        val pending = inFlight.keys.sorted() + waiting.map { it.sequence }
        inFlight.clear(); waiting.clear()
        pending.forEach { onFailed?.invoke(it) }
    }

    private fun endCodec() {
        val c = codec ?: return
        codec = null
        freeInputs.clear()
        try { c.stop() } catch (_: Exception) {}
        try { c.release() } catch (_: Exception) {}
    }

    companion object {
        private const val MAX_QUEUED = 32
        private const val STALE_NANOS = 1_500_000_000L
        fun mimeOf(codec: DesktopVideoPacket.Codec) =
            if (codec == DesktopVideoPacket.Codec.Hevc) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC

        private val isEmulator get() = Build.FINGERPRINT.contains("generic") || Build.HARDWARE.contains("ranchu") || Build.HARDWARE.contains("goldfish")

        /**
         * What this phone decodes well, best first. HEVC only with a hardware decoder (the host prefers it, and a
         * software decoder is too slow for a large screen); H.264 with any decoder. The emulator gets both.
         */
        val codecs: List<DesktopVideoPacket.Codec> by lazy {
            val infos = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { !it.isEncoder }
            fun decoders(mime: String) = infos.filter { info -> info.supportedTypes.any { it.equals(mime, true) } }
            fun hardware(info: MediaCodecInfo) = if (Build.VERSION.SDK_INT >= 29) info.isHardwareAccelerated
                else !info.name.startsWith("OMX.google.") && !info.name.startsWith("c2.android.")
            val found = mutableListOf<DesktopVideoPacket.Codec>()
            val hevc = decoders(MediaFormat.MIMETYPE_VIDEO_HEVC)
            if (hevc.any(::hardware) || (isEmulator && hevc.isNotEmpty())) found += DesktopVideoPacket.Codec.Hevc
            if (decoders(MediaFormat.MIMETYPE_VIDEO_AVC).isNotEmpty()) found += DesktopVideoPacket.Codec.H264
            found
        }
    }
}
