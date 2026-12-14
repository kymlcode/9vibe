package cc.ninevibe.transport

/**
 * What the screen needs to know about a picture that came from the computer, decoded and shrunk to a size the phone can hold.
 * The app implements it around its bitmap (the decoding itself is the platform's).
 */
interface ShownImage {
    /** Size of the picture as stored (before shrinking), in pixels, with its orientation applied. */
    val originalWidth: Int
    val originalHeight: Int
    val wasShrunk: Boolean
}

/**
 * The rules for decoding a picture from the computer, free of any platform. The bytes are untrusted: the decoder reads the
 * declared size from the header first and refuses an absurd one ([admit]), then asks for a bitmap no larger than [MAX_PIXEL] on
 * its longest side ([sampleSize] and [targetSize]), so a 40-megapixel photo never exists in memory at full size.
 */
object RemoteImage {
    sealed class DecodeError(message: String) : Exception(message) {
        /** The platform does not recognise the bytes (not a picture, a format this system lacks, or damaged). */
        object Unreadable : DecodeError("unreadable picture")
        /** The header declares more pixels than the allowance: a decompression bomb or a huge scan. */
        class TooManyPixels(val width: Int, val height: Int) : DecodeError("too many pixels: $width x $height")
    }

    /** Longest side of the bitmap handed to the screen: 4096 x 4096 x 4 bytes is 64 MB at most. */
    const val MAX_PIXEL = 4096
    /** What the header may declare (40 megapixels, a 7000 x 5700 photo; half of that for a source deeper than 8 bits). */
    const val MAX_PIXEL_COUNT = 40_000_000

    /** Throws [DecodeError] for a header that is empty, or declares more pixels than allowed. [bitsPerChannel] above 8 halves the allowance. */
    fun admit(width: Int, height: Int, bitsPerChannel: Int = 8, maxPixelCount: Int = MAX_PIXEL_COUNT) {
        if (width <= 0 || height <= 0) throw DecodeError.Unreadable
        val allowed = if (bitsPerChannel > 8) maxPixelCount / 2 else maxPixelCount
        if (width > allowed / height) throw DecodeError.TooManyPixels(width, height)
    }

    /** The largest power of two by which a decoder may skip pixels while the longest side stays at or above [maxPixel]. */
    fun sampleSize(width: Int, height: Int, maxPixel: Int = MAX_PIXEL): Int {
        var sample = 1
        val longest = maxOf(width, height)
        while (longest / (sample * 2) >= maxPixel) sample *= 2
        return sample
    }

    /** The size a bitmap of [width] x [height] is brought to: unchanged when it already fits, else the longest side is [maxPixel]. */
    fun targetSize(width: Int, height: Int, maxPixel: Int = MAX_PIXEL): Pair<Int, Int> {
        val longest = maxOf(width, height)
        if (longest <= maxPixel) return width to height
        val scale = maxPixel.toDouble() / longest
        return maxOf(1, Math.round(width * scale).toInt()) to maxOf(1, Math.round(height * scale).toInt())
    }
}
