package cc.ninevibe.transport

/**
 * How many of the computer's packets were lost on the way. The encrypted records (DTLS 1.2) carry a running number in the clear.
 * Nothing here is verified: anybody who can send to this port can spoil the count, and nothing else.
 */
class RecordCounter {
    data class Counts(val received: Int, val lost: Int)

    private var received = 0
    private var first: Long? = null
    private var highest = 0L

    fun add(packet: ByteArray, length: Int = packet.size) {
        var at = 0
        while (at + HEAD_BYTES <= length) {
            val size = (packet[at + 11].toInt() and 0xff shl 8) or (packet[at + 12].toInt() and 0xff)
            if ((packet[at].toInt() and 0xff) == APPLICATION_DATA) {
                // 48 bits, behind the two of the epoch.
                var number = 0L
                for (i in at + 5 until at + 11) number = (number shl 8) or (packet[i].toLong() and 0xff)
                add(number)
            }
            at += HEAD_BYTES + size
        }
    }

    private fun add(number: Long) {
        if (first != null && Math.abs(number - highest) > MAX_JUMP) { received = 0; first = null; highest = 0 }
        if (number < (first ?: 0)) return          // from before the last `take`, where it was counted as lost
        received++
        first = first ?: number
        highest = maxOf(highest, number)
    }

    /** What was counted so far; the next count starts after the newest record. */
    fun take(): Counts? {
        val start = first ?: return null
        if (received == 0) return null
        val counts = Counts(received, maxOf(0L, highest - start + 1 - received).toInt())
        first = highest + 1
        received = 0
        return counts
    }

    private companion object {
        const val HEAD_BYTES = 13
        const val APPLICATION_DATA = 23
        /** More than this between two records is not loss: the count starts again. */
        const val MAX_JUMP = 10_000
    }
}
