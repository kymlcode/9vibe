package cc.ninevibe.android.files

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import cc.ninevibe.transport.RemoteImage
import cc.ninevibe.transport.ShownImage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayInputStream

/** A picture from the computer, decoded and shrunk to what the phone can hold (the iPhone's `DecodedImage`). */
class DecodedImage(
    val bitmap: Bitmap,
    override val originalWidth: Int,
    override val originalHeight: Int,
    override val wasShrunk: Boolean,
) : ShownImage

/**
 * Decodes untrusted picture bytes without ever holding a huge bitmap: the header is read first and an absurd size refused
 * ([RemoteImage.admit]), then the picture is decoded at a power-of-two sample size no larger than [RemoteImage.MAX_PIXEL] on its
 * longest side ([RemoteImage.sampleSize], [RemoteImage.targetSize]), and turned upright by its EXIF orientation. The rules are in
 * `transport` and tested there; this is the part that needs Android.
 */
object ImageDecoding {
    suspend fun decode(bytes: ByteArray): ShownImage = withContext(Dispatchers.Default) { decodeNow(bytes) }

    private fun decodeNow(bytes: ByteArray): DecodedImage {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outMimeType == null) throw RemoteImage.DecodeError.Unreadable
        RemoteImage.admit(bounds.outWidth, bounds.outHeight)
        val options = BitmapFactory.Options().apply {
            inSampleSize = RemoteImage.sampleSize(bounds.outWidth, bounds.outHeight)
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: throw RemoteImage.DecodeError.Unreadable
        val orientation = try {
            ExifInterface(ByteArrayInputStream(bytes)).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
        } catch (_: java.io.IOException) { ExifInterface.ORIENTATION_NORMAL }
        val matrix = Matrix()
        var swapped = false
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> { matrix.postRotate(90f); matrix.postScale(-1f, 1f); swapped = true }
            ExifInterface.ORIENTATION_ROTATE_90 -> { matrix.postRotate(90f); swapped = true }
            ExifInterface.ORIENTATION_TRANSVERSE -> { matrix.postRotate(270f); matrix.postScale(-1f, 1f); swapped = true }
            ExifInterface.ORIENTATION_ROTATE_270 -> { matrix.postRotate(270f); swapped = true }
        }
        var bitmap = decoded
        if (!matrix.isIdentity) {
            val turned = Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
            if (turned !== decoded) decoded.recycle()
            bitmap = turned
        }
        // Sampling by a power of two can leave the longest side up to twice the cap: the last step brings it to the cap exactly.
        val (w, h) = RemoteImage.targetSize(bitmap.width, bitmap.height)
        if (w != bitmap.width || h != bitmap.height) {
            val scaled = Bitmap.createScaledBitmap(bitmap, w, h, true)
            if (scaled !== bitmap) bitmap.recycle()
            bitmap = scaled
        }
        val originalWidth = if (swapped) bounds.outHeight else bounds.outWidth
        val originalHeight = if (swapped) bounds.outWidth else bounds.outHeight
        return DecodedImage(bitmap, originalWidth, originalHeight, wasShrunk = bitmap.width < originalWidth || bitmap.height < originalHeight)
    }
}
