package cc.ninevibe.protocol

import java.util.Base64

/** Base64 the way Node's `Buffer.from(s, "base64")` reads it: padding optional, URL-safe letters accepted, whitespace
 *  ignored. Anything undecodable is empty, as in the other clients. */
object B64 {
    fun encode(bytes: ByteArray): String = Base64.getEncoder().encodeToString(bytes)

    fun decode(text: String): ByteArray {
        val t = StringBuilder(text.filterNot { it.isWhitespace() }.replace('-', '+').replace('_', '/'))
        while (t.length % 4 != 0) t.append('=')
        return try { Base64.getDecoder().decode(t.toString()) } catch (_: IllegalArgumentException) { ByteArray(0) }
    }
}

object Hex {
    private const val DIGITS = "0123456789abcdef"

    fun encode(bytes: ByteArray): String = buildString(bytes.size * 2) {
        for (b in bytes) { append(DIGITS[(b.toInt() shr 4) and 0xf]); append(DIGITS[b.toInt() and 0xf]) }
    }

    fun decode(text: String): ByteArray? {
        if (text.length % 2 != 0) return null
        return ByteArray(text.length / 2) { i ->
            val hi = Character.digit(text[2 * i], 16); val lo = Character.digit(text[2 * i + 1], 16)
            if (hi < 0 || lo < 0) return null
            ((hi shl 4) or lo).toByte()
        }
    }
}
