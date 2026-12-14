package cc.ninevibe.transport

// What the computer's screen arrives as (shared/protocol.md 11a and 11a-2): image tiles and hardware-encoded video
// pictures. Everything here is host-controlled input, so every length is checked against the data; a corrupt frame
// yields fewer tiles or no packet, never a crash. Same rules as the iOS `TileBatch`, `DesktopVideoPacket`, `StreamMeter`.

private fun ByteArray.u8(i: Int) = this[i].toInt() and 0xFF
private fun ByteArray.le16(i: Int) = u8(i) or (u8(i + 1) shl 8)
private fun ByteArray.le32(i: Int): Long = (le16(i).toLong()) or (le16(i + 2).toLong() shl 16)
private fun ByteArray.le64(i: Int): Long = le32(i) or (le32(i + 4) shl 32)
private fun ByteArray.be64(i: Int): Long { var v = 0L; for (k in 0 until 8) v = (v shl 8) or u8(i + k).toLong(); return v }
private fun ByteArray.be32(i: Int): Long = (u8(i).toLong() shl 24) or (u8(i + 1).toLong() shl 16) or (u8(i + 2).toLong() shl 8) or u8(i + 3).toLong()

/**
 * One `tiles-bin-v2` frame: u32 LE tileCount, f64 BIG-endian timestamp, then per tile seven u32 LE (tileIndex, x, y,
 * width, height, imageSize, hash) and `imageSize` bytes of WebP (macOS, Linux) or JPEG (Windows).
 */
class TileBatch(
    /** Exactly as sent (milliseconds since the epoch). The ack must carry this value unchanged. */
    val timestamp: Double,
    val tiles: List<Tile>,
    /** Tiles the header promised that were not usable: cut off, over a size limit, or empty. */
    val skipped: Int,
) {
    class Tile(
        val index: Int,
        /** Where the tile goes, in capture pixels of the screen `screen-dimensions` announced. */
        val x: Int, val y: Int, val width: Int, val height: Int,
        /** The host's change checksum (for `request-screen-with-hashes`). */
        val hash: Long,
        /** The encoded image; it can be smaller than the rect (draw it stretched). */
        val image: ByteArray,
    ) {
        override fun equals(other: Any?) = other is Tile && index == other.index && x == other.x && y == other.y &&
            width == other.width && height == other.height && hash == other.hash && image.contentEquals(other.image)
        override fun hashCode() = index * 31 + x
    }

    sealed class ParseError(message: String) : Exception(message) {
        object TooShort : ParseError("too short")
        object BadTimestamp : ParseError("bad timestamp")
        class TooManyTiles(val count: Long) : ParseError("too many tiles: $count")
    }

    companion object {
        const val HEADER_SIZE = 12
        const val TILE_HEADER_SIZE = 28
        const val MAX_TILES = 1024
        const val MAX_IMAGE_BYTES = 2 * 1024 * 1024
        const val MAX_TILE_EDGE = 2048
        const val MAX_ORIGIN = 65_536

        fun parse(data: ByteArray): TileBatch {
            if (data.size < HEADER_SIZE) throw ParseError.TooShort
            val declared = data.le32(0)
            val timestamp = Double.fromBits(data.be64(4))
            if (!timestamp.isFinite()) throw ParseError.BadTimestamp
            if (declared > MAX_TILES) throw ParseError.TooManyTiles(declared)
            val tiles = mutableListOf<Tile>()
            var offset = HEADER_SIZE
            var seen = 0
            while (seen < declared) {
                if (data.size - offset < TILE_HEADER_SIZE) break
                fun field(i: Int) = data.le32(offset + i * 4)
                val size = field(5)
                if (size > data.size - offset - TILE_HEADER_SIZE) break
                val index = field(0); val x = field(1); val y = field(2); val w = field(3); val h = field(4)
                val hash = field(6)
                val imageStart = offset + TILE_HEADER_SIZE
                offset = imageStart + size.toInt()
                seen += 1
                if (size <= 0 || size > MAX_IMAGE_BYTES || w <= 0 || h <= 0 || w > MAX_TILE_EDGE || h > MAX_TILE_EDGE ||
                    x > MAX_ORIGIN || y > MAX_ORIGIN) continue
                tiles += Tile(index.toInt(), x.toInt(), y.toInt(), w.toInt(), h.toInt(), hash, data.copyOfRange(imageStart, offset))
            }
            return TileBatch(timestamp, tiles, declared.toInt() - tiles.size)
        }
    }
}

/** One encoded picture of the computer's screen (`video-bin-v1`); the decoder only sees lengths that add up. */
class DesktopVideoPacket(
    val codec: Codec,
    /** Can be decoded without the pictures before it. */
    val isKey: Boolean,
    /** Nothing moved on the screen: the same picture again, sharper. */
    val isRefinement: Boolean,
    /** Counts up by one per picture (u32). */
    val sequence: Long,
    /** When the picture was on the computer's display (ms since 1970, the computer's clock). */
    val timestamp: Double,
    val width: Int,
    val height: Int,
    /** From the computer's display to the finished packet. */
    val hostDelayMs: Double,
    /** Codec parameter sets (VPS/SPS/PPS or SPS/PPS), on key frames only. */
    val parameterSets: List<ByteArray>,
    /** NAL units, each behind a 4-byte big-endian length. */
    val payload: ByteArray,
    /** The part of the display the picture shows, null for all of it. */
    val region: Region? = null,
) {
    enum class Codec(val wire: Int, val wireName: String) {
        H264(1, "h264"), Hevc(2, "hevc");
        companion object {
            fun of(wire: Int) = entries.firstOrNull { it.wire == wire }
            fun named(name: String?) = entries.firstOrNull { it.wireName == name }
        }
    }

    /** A part of the display, as fractions of its width and height from its top left corner. */
    data class Region(val x: Double, val y: Double, val w: Double, val h: Double)

    /** The NAL units as Annex B (start codes), what Android's MediaCodec takes. */
    fun annexB(): ByteArray = toAnnexB(payload)

    companion object {
        const val HEADER_SIZE = 24
        const val MAX_EDGE = 16_384
        const val MAX_PARAMETER_SETS = 16
        private const val REGION_FLAG = 4

        /** The sequence number alone, also of a packet that is otherwise unusable (it still has to be acknowledged). */
        fun sequence(data: ByteArray): Long? = if (data.size >= HEADER_SIZE && data.u8(0) == 1) data.le32(4) else null

        fun parse(data: ByteArray): DesktopVideoPacket? {
            if (data.size <= HEADER_SIZE || data.u8(0) != 1) return null
            val codec = Codec.of(data.u8(1)) ?: return null
            val flags = data.u8(2)
            val setCount = data.u8(3)
            val timestamp = Double.fromBits(data.le64(8))
            val width = data.le16(16)
            val height = data.le16(18)
            val isKey = flags and 1 != 0
            if (!timestamp.isFinite() || width !in 1..MAX_EDGE || height !in 1..MAX_EDGE || setCount > MAX_PARAMETER_SETS ||
                isKey != (setCount > 0)) return null
            var at = HEADER_SIZE
            var region: Region? = null
            if (flags and REGION_FLAG != 0) {
                if (data.size <= HEADER_SIZE + 8) return null
                val v = (0 until 4).map { data.le16(HEADER_SIZE + it * 2) / 65535.0 }
                if (v[2] <= 0 || v[3] <= 0 || v[0] + v[2] > 1.0001 || v[1] + v[3] > 1.0001) return null
                region = Region(v[0], v[1], v[2], v[3])
                at += 8
            }
            val sets = mutableListOf<ByteArray>()
            repeat(setCount) {
                if (at + 2 > data.size) return null
                val size = data.le16(at)
                at += 2
                if (size <= 0 || at + size > data.size) return null
                sets += data.copyOfRange(at, at + size)
                at += size
            }
            val payload = data.copyOfRange(at, data.size)
            if (!hasWholeUnits(payload)) return null
            return DesktopVideoPacket(codec, isKey, flags and 2 != 0, data.le32(4), timestamp, width, height,
                data.le16(20) / 10.0, sets, payload, region)
        }

        private fun hasWholeUnits(payload: ByteArray): Boolean {
            var at = 0
            while (at < payload.size) {
                if (at + 4 > payload.size) return false
                val size = payload.be32(at)
                if (size <= 0 || size > payload.size - at - 4) return false
                at += 4 + size.toInt()
            }
            return at > 0
        }

        private val START_CODE = byteArrayOf(0, 0, 0, 1)

        /** 4-byte big-endian length prefixes to start codes; the lengths were checked by [parse]. */
        fun toAnnexB(lengthPrefixed: ByteArray): ByteArray {
            val out = lengthPrefixed.copyOf()
            var at = 0
            while (at + 4 <= out.size) {
                val size = lengthPrefixed.be32(at)
                if (size <= 0 || size > out.size - at - 4) break
                System.arraycopy(START_CODE, 0, out, at, 4)
                at += 4 + size.toInt()
            }
            return out
        }

        /** A parameter set behind a start code (MediaCodec's `csd-*` buffers). */
        fun withStartCode(unit: ByteArray): ByteArray = START_CODE + unit
    }
}

/** What the remote desktop stream does right now, for the readout on the picture. */
data class StreamStats(
    /** Pictures that showed something new, per second. */
    val picturesPerSecond: Double,
    val kbps: Int,
    /** From the computer's display to the packet leaving it; null for image tiles. */
    val hostDelayMs: Double?,
    /** From the computer sending a picture to its hearing it was drawn; null for image tiles. */
    val roundTripMs: Int?,
    val decodeMs: Double?,
    /** `HEVC`, `H264` or null for image tiles. */
    val codec: String?,
    val width: Int,
    val height: Int,
    /** What the computer currently allows itself, in kbps. */
    val limitKbps: Int?,
    /** How the connection the stream runs on reaches the computer; null through the relay. Set by the owner, not the session. */
    val direct: DirectPath? = null,
) {
    /** `HEVC 2992×1934` */
    val pictureText get() = listOfNotNull(codec, "$width×$height").joinToString(" ")
    /** `57 fps · 3.9 Mbps` */
    val rateText: String get() {
        val mbps = kbps / 1000.0
        return "${Math.round(picturesPerSecond)} fps · " + String.format(java.util.Locale.ROOT, if (mbps < 10) "%.1f Mbps" else "%.0f Mbps", mbps)
    }
    /** Computer, network there and back, and decoding, in milliseconds. */
    val delayMs: Int? get() = roundTripMs?.let { it + Math.round(hostDelayMs ?: 0.0).toInt() }
}

/** Adds up the last two seconds. */
internal class StreamMeter {
    private class Entry(val at: Double, val bytes: Int, val isNew: Boolean, val hostDelay: Double?)
    private val entries = ArrayDeque<Entry>()
    private val decodes = ArrayDeque<Pair<Double, Double>>()

    fun received(at: Double, bytes: Int, isNew: Boolean, hostDelay: Double? = null) {
        entries.addLast(Entry(at, bytes, isNew, hostDelay)); trim(at)
    }

    fun decoded(at: Double, ms: Double) { decodes.addLast(at to ms); trim(at) }

    fun clear() { entries.clear(); decodes.clear() }

    private fun trim(now: Double) {
        while (entries.isNotEmpty() && entries.first().at <= now - WINDOW) entries.removeFirst()
        while (decodes.isNotEmpty() && decodes.first().first <= now - WINDOW) decodes.removeFirst()
    }

    data class Summary(val picturesPerSecond: Double, val kbps: Int, val hostDelay: Double?, val decodeMs: Double?)

    fun summary(now: Double): Summary {
        trim(now)
        val fresh = entries.filter { it.isNew }
        val delays = fresh.mapNotNull { it.hostDelay }
        return Summary(fresh.size / WINDOW, (entries.sumOf { it.bytes.toLong() } * 8 / 1000.0 / WINDOW).toInt(),
            delays.takeIf { it.isNotEmpty() }?.average(), decodes.takeIf { it.isNotEmpty() }?.map { it.second }?.average())
    }

    companion object { const val WINDOW = 2.0 }
}

/**
 * What may be decoded from a screen tile. The bytes come from the computer (or whoever sits on the path), and a decoder
 * allocates whatever size a header declares, so everything that is not WebP or JPEG no larger than its tile is refused
 * BEFORE decoding: the format by its first bytes, the size by reading the header here (no pixels are decoded).
 */
object TileImageGuard {
    sealed class Verdict {
        data class Ok(val width: Int, val height: Int) : Verdict()
        object UnsupportedFormat : Verdict()
        object Unreadable : Verdict()
        object TooLarge : Verdict()
    }

    const val MAX_TILE_PIXELS = TileBatch.MAX_TILE_EDGE * TileBatch.MAX_TILE_EDGE
    const val MAX_BATCH_PIXELS = 16_000_000
    const val SIZE_TOLERANCE = 2

    fun isJpeg(d: ByteArray) = d.size >= 3 && d.u8(0) == 0xFF && d.u8(1) == 0xD8 && d.u8(2) == 0xFF

    fun isWebP(d: ByteArray) = d.size >= 12 && d.u8(0) == 0x52 && d.u8(1) == 0x49 && d.u8(2) == 0x46 && d.u8(3) == 0x46 &&
        d.u8(8) == 0x57 && d.u8(9) == 0x45 && d.u8(10) == 0x42 && d.u8(11) == 0x50

    fun inspect(image: ByteArray, rectWidth: Int, rectHeight: Int): Verdict {
        val size = when {
            isJpeg(image) -> jpegSize(image)
            isWebP(image) -> webpSize(image)
            else -> return Verdict.UnsupportedFormat
        } ?: return Verdict.Unreadable
        val (w, h) = size
        if (w <= 0 || h <= 0) return Verdict.Unreadable
        if (w > rectWidth + SIZE_TOLERANCE || h > rectHeight + SIZE_TOLERANCE || w > TileBatch.MAX_TILE_EDGE ||
            h > TileBatch.MAX_TILE_EDGE || w.toLong() * h > MAX_TILE_PIXELS) return Verdict.TooLarge
        return Verdict.Ok(w, h)
    }

    /** The tiles of a message that may be decoded, with a cap on the total decoded pixels. */
    fun admit(tiles: List<TileBatch.Tile>, maxBatchPixels: Int = MAX_BATCH_PIXELS): List<TileBatch.Tile> {
        var total = 0L
        return tiles.filter { tile ->
            val v = inspect(tile.image, tile.width, tile.height) as? Verdict.Ok ?: return@filter false
            val px = v.width.toLong() * v.height
            if (total + px > maxBatchPixels) return@filter false
            total += px
            true
        }
    }

    /** Width and height from the first start-of-frame marker. */
    internal fun jpegSize(d: ByteArray): Pair<Int, Int>? {
        var i = 2
        while (i + 4 <= d.size) {
            if (d.u8(i) != 0xFF) return null
            val marker = d.u8(i + 1)
            if (marker == 0xFF) { i += 1; continue }
            if (marker == 0xD8 || marker == 0x01 || marker in 0xD0..0xD7) { i += 2; continue }
            if (marker == 0xD9 || marker == 0xDA) return null
            val length = (d.u8(i + 2) shl 8) or d.u8(i + 3)
            if (length < 2) return null
            val isSof = marker in 0xC0..0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC
            if (isSof) {
                if (i + 9 > d.size) return null
                val h = (d.u8(i + 5) shl 8) or d.u8(i + 6)
                val w = (d.u8(i + 7) shl 8) or d.u8(i + 8)
                return w to h
            }
            i += 2 + length
        }
        return null
    }

    /** Width and height from the first chunk: VP8 (lossy), VP8L (lossless) or VP8X (extended). */
    internal fun webpSize(d: ByteArray): Pair<Int, Int>? {
        if (d.size < 30) return null
        val chunk = String(d, 12, 4, Charsets.US_ASCII)
        return when (chunk) {
            "VP8 " -> {
                // Frame tag (3 bytes), start code 9D 01 2A, then 14-bit width and height.
                if (d.u8(23) != 0x9D || d.u8(24) != 0x01 || d.u8(25) != 0x2A) return null
                (d.le16(26) and 0x3FFF) to (d.le16(28) and 0x3FFF)
            }
            "VP8L" -> {
                if (d.u8(20) != 0x2F) return null
                val bits = d.le32(21)
                ((bits and 0x3FFF) + 1).toInt() to (((bits shr 14) and 0x3FFF) + 1).toInt()
            }
            "VP8X" -> {
                val w = d.u8(24) or (d.u8(25) shl 8) or (d.u8(26) shl 16)
                val h = d.u8(27) or (d.u8(28) shl 8) or (d.u8(29) shl 16)
                (w + 1) to (h + 1)
            }
            else -> null
        }
    }
}
