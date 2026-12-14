package cc.ninevibe.transport

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Tile frames, video packets and the image guard, against bytes built by hand from shared/protocol.md 11a and 11a-2. */
class DesktopFramesTest {
    private fun le16(v: Int) = byteArrayOf((v and 0xFF).toByte(), ((v shr 8) and 0xFF).toByte())
    private fun le32(v: Long) = byteArrayOf((v and 0xFF).toByte(), ((v shr 8) and 0xFF).toByte(), ((v shr 16) and 0xFF).toByte(), ((v shr 24) and 0xFF).toByte())
    private fun be64(v: Long) = ByteArray(8) { ((v shr (56 - 8 * it)) and 0xFF).toByte() }
    private fun le64(v: Long) = ByteArray(8) { ((v shr (8 * it)) and 0xFF).toByte() }
    private fun tile(index: Long = 0, w: Long = 128, h: Long = 128, image: ByteArray = byteArrayOf(1, 2, 3), declared: Long? = null) =
        le32(index) + le32(0) + le32(0) + le32(w) + le32(h) + le32(declared ?: image.size.toLong()) + le32(0) + image
    private fun frame(ts: Double, vararg tiles: ByteArray, count: Long = tiles.size.toLong()) =
        le32(count) + be64(ts.toRawBits()) + tiles.fold(ByteArray(0)) { a, b -> a + b }
    private fun bytes(vararg v: Int) = ByteArray(v.size) { v[it].toByte() }
    private fun resource(name: String) = javaClass.getResourceAsStream("/tiles/$name")!!.readBytes()

    @Test fun goldenFrameWithBigEndianTimestampAndLittleEndianTiles() {
        val data = bytes(
            2, 0, 0, 0,
            0x3F, 0xF0, 0, 0, 0, 0, 0, 0,
            7, 0, 0, 0, 128, 0, 0, 0, 0, 1, 0, 0, 128, 0, 0, 0, 64, 0, 0, 0, 3, 0, 0, 0, 0xEF, 0xBE, 0xAD, 0xDE,
            0xAA, 0xBB, 0xCC,
            8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0,
            0x11)
        val batch = TileBatch.parse(data)
        assertEquals(1.0, batch.timestamp, 0.0)
        assertEquals(0, batch.skipped)
        assertEquals(TileBatch.Tile(7, 128, 256, 128, 64, 0xDEADBEEFL, bytes(0xAA, 0xBB, 0xCC)), batch.tiles[0])
        assertArrayEquals(bytes(0x11), batch.tiles[1].image)
    }

    @Test fun timestampKeepsEveryBit() {
        val ts = 1_763_459_000_123.456
        assertEquals(ts.toRawBits(), TileBatch.parse(frame(ts, tile())).timestamp.toRawBits())
    }

    @Test fun refusedHeaders() {
        for (n in listOf(0, 1, 11)) try { TileBatch.parse(ByteArray(n)); throw AssertionError() } catch (_: TileBatch.ParseError.TooShort) {}
        try { TileBatch.parse(le32(0xFFFF_FFFFL) + be64(1.0.toRawBits())); throw AssertionError() } catch (_: TileBatch.ParseError.TooManyTiles) {}
        TileBatch.parse(frame(1.0, count = TileBatch.MAX_TILES.toLong()))
        for (bits in listOf(Double.NaN.toRawBits(), Double.POSITIVE_INFINITY.toRawBits()))
            try { TileBatch.parse(le32(0) + be64(bits)); throw AssertionError() } catch (_: TileBatch.ParseError.BadTimestamp) {}
    }

    @Test fun cutOffAndOversizedTilesAreSkippedInStep() {
        val cut = frame(3.0, tile(1, image = bytes(1, 1)), tile(2, image = bytes(2, 2, 2, 2)), count = 3).let { it.copyOf(it.size - 2) }
        val a = TileBatch.parse(cut)
        assertEquals(listOf(1), a.tiles.map { it.index }); assertEquals(2, a.skipped)
        val b = TileBatch.parse(frame(1.0, tile(image = bytes(1, 2, 3), declared = 0xFFFF_FFFFL)))
        assertTrue(b.tiles.isEmpty()); assertEquals(1, b.skipped)
        val big = ByteArray(TileBatch.MAX_IMAGE_BYTES + 1)
        val c = TileBatch.parse(frame(1.0, tile(1, image = big), tile(2, image = bytes(5)), tile(3, w = 0), tile(4, h = 4096)))
        assertEquals(listOf(2), c.tiles.map { it.index }); assertEquals(3, c.skipped)
    }

    @Test fun randomGarbageNeverCrashes() {
        val rnd = java.util.Random(7)
        repeat(2000) {
            val d = ByteArray(rnd.nextInt(200)).also(rnd::nextBytes)
            runCatching { TileBatch.parse(d) }
            DesktopVideoPacket.parse(d)
            TileImageGuard.inspect(d, 128, 128)
        }
    }

    // video

    private fun packet(seq: Long = 9, codec: Int = 2, flags: Int = 1, sets: List<ByteArray> = listOf(bytes(0x40, 1), bytes(0x42, 1, 2)),
                       region: ByteArray? = null, nal: ByteArray = bytes(0, 0, 0, 3, 0x26, 1, 2), w: Int = 1920, h: Int = 1080) =
        bytes(1, codec, flags, sets.size) + le32(seq) + le64(1234.5.toRawBits()) + le16(w) + le16(h) + le16(125) + le16(0) +
            (region ?: ByteArray(0)) + sets.fold(ByteArray(0)) { a, s -> a + le16(s.size) + s } + nal

    @Test fun aKeyFrameIsParsed() {
        val p = DesktopVideoPacket.parse(packet())!!
        assertEquals(DesktopVideoPacket.Codec.Hevc, p.codec)
        assertTrue(p.isKey)
        assertEquals(9L, p.sequence)
        assertEquals(1234.5, p.timestamp, 0.0)
        assertEquals(1920, p.width); assertEquals(1080, p.height)
        assertEquals(12.5, p.hostDelayMs, 0.0)
        assertEquals(2, p.parameterSets.size)
        assertArrayEquals(bytes(0, 0, 0, 1, 0x26, 1, 2), p.annexB())
        assertNull(p.region)
    }

    @Test fun aRegionPictureCarriesItsPart() {
        val half = 32767
        val p = DesktopVideoPacket.parse(packet(flags = 1 or 4, region = le16(0) + le16(half) + le16(half) + le16(half)))!!
        assertEquals(0.5, p.region!!.y, 0.001)
        assertNull(DesktopVideoPacket.parse(packet(flags = 1 or 4, region = le16(40000) + le16(0) + le16(40000) + le16(100))))
    }

    @Test fun packetsWhoseLengthsDoNotAddUpAreRefused() {
        assertNull("key without parameter sets", DesktopVideoPacket.parse(packet(sets = emptyList())))
        assertNull("parameter sets on a delta", DesktopVideoPacket.parse(packet(flags = 0)))
        assertNull("unknown codec", DesktopVideoPacket.parse(packet(codec = 3)))
        assertNull("NAL longer than the data", DesktopVideoPacket.parse(packet(nal = bytes(0, 0, 0, 9, 1))))
        assertNull("no picture", DesktopVideoPacket.parse(packet(nal = ByteArray(0))))
        assertNull("zero width", DesktopVideoPacket.parse(packet(w = 0)))
        assertEquals(9L, DesktopVideoPacket.sequence(packet(codec = 3)))
        assertNotNull(DesktopVideoPacket.parse(packet(flags = 0, sets = emptyList())))
    }

    @Test fun twoUnitsBecomeAnnexB() {
        val nal = bytes(0, 0, 0, 2, 0xA, 0xB, 0, 0, 0, 1, 0xC)
        assertArrayEquals(bytes(0, 0, 0, 1, 0xA, 0xB, 0, 0, 0, 1, 0xC), DesktopVideoPacket.toAnnexB(nal))
    }

    // image guard

    @Test fun realTilesAreReadFromTheirHeaders() {
        for (name in listOf("a.jpg", "lossy.webp", "lossless.webp", "alpha.webp"))
            assertEquals(name, TileImageGuard.Verdict.Ok(64, 32), TileImageGuard.inspect(resource(name), 64, 32))
        assertEquals(TileImageGuard.Verdict.UnsupportedFormat, TileImageGuard.inspect(resource("a.png"), 64, 32))
    }

    @Test fun aPictureLargerThanItsTileIsRefused() {
        assertEquals(TileImageGuard.Verdict.TooLarge, TileImageGuard.inspect(resource("lossy.webp"), 32, 32))
        assertEquals("rounding is allowed", TileImageGuard.Verdict.Ok(64, 32), TileImageGuard.inspect(resource("a.jpg"), 62, 30))
        // A lossless header that claims 12000 x 12000.
        val huge = resource("lossless.webp").copyOf()
        val bits = (12000L - 1) or ((12000L - 1) shl 14)
        for (i in 0 until 4) huge[21 + i] = ((bits shr (8 * i)) and 0xFF).toByte()
        assertEquals(TileImageGuard.Verdict.TooLarge, TileImageGuard.inspect(huge, 128, 128))
        assertEquals(TileImageGuard.Verdict.Unreadable, TileImageGuard.inspect(resource("a.jpg").copyOf(20), 64, 32))
    }

    @Test fun aBatchIsCappedInTotalPixels() {
        val t = { i: Int -> TileBatch.Tile(i, 0, 0, 64, 32, 0, resource("a.jpg")) }
        val admitted = TileImageGuard.admit(listOf(t(1), t(2), t(3)), maxBatchPixels = 64 * 32 * 2)
        assertEquals(listOf(1, 2), admitted.map { it.index })
    }
}
