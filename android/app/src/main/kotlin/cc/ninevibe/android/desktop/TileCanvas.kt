package cc.ninevibe.android.desktop

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.os.Handler
import android.os.Looper
import cc.ninevibe.transport.TileBatch
import cc.ninevibe.transport.TileImageGuard
import java.util.concurrent.Executors

/**
 * The screen built from image tiles (shared/protocol.md 11a): tiles are checked ([TileImageGuard]) and decoded off the
 * main thread, then painted into one bitmap of the capture size on the main thread, and only then acknowledged.
 */
class TileCanvas(private val onChanged: () -> Unit) {
    var bitmap: Bitmap? = null
        private set
    private val main = Handler(Looper.getMainLooper())
    private val decoder = Executors.newSingleThreadExecutor { r -> Thread(r, "desktop-tiles").apply { isDaemon = true } }
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    /** Called when batches were dropped because too many waited: the screen should ask for a full picture. */
    var onOverflow: (() -> Unit)? = null
    /** Canvas pixels per screen pixel: large screens are scaled down to at most [MAX_PIXELS]. */
    private var scale = 1.0
    private var pending = 0
    /** Bumped by [reset], so tiles decoded for an older screen are not painted onto a new one. */
    private var generation = 0

    /** A new capture size: a fresh black canvas. */
    fun resize(width: Int, height: Int) {
        val b = bitmap
        val s = minOf(1.0, Math.sqrt(MAX_PIXELS.toDouble() / (width.toDouble() * height)))
        val w = maxOf(1, (width * s).toInt())
        val h = maxOf(1, (height * s).toInt())
        if (b != null && b.width == w && b.height == h) return
        generation++
        scale = s
        b?.recycle()
        bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.BLACK) }
        onChanged()
    }

    fun reset() {
        generation++
        bitmap?.eraseColor(Color.BLACK)
        onChanged()
    }

    /** Decodes and paints the batch; `done` runs on the main thread once it is on the canvas (or dropped). */
    fun apply(batch: TileBatch, done: () -> Unit) {
        val gen = generation
        // A host that ignores acks must not fill the phone's memory: drop (and acknowledge) what does not fit.
        if (pending >= MAX_PENDING) { done(); onOverflow?.invoke(); return }
        pending++
        val sc = scale
        decoder.execute {
            val decoded = TileImageGuard.admit(batch.tiles).mapNotNull { t ->
                BitmapFactory.decodeByteArray(t.image, 0, t.image.size)?.let { t to it }
            }
            main.post {
                pending--
                val b = bitmap
                if (gen == generation && b != null) {
                    val c = Canvas(b)
                    for ((t, img) in decoded) c.drawBitmap(img, null, Rect((t.x * sc).toInt(), (t.y * sc).toInt(),
                        ((t.x + t.width) * sc).toInt(), ((t.y + t.height) * sc).toInt()), paint)
                    onChanged()
                }
                decoded.forEach { it.second.recycle() }
                done()
            }
        }
    }

    companion object {
        /** Same cap as the iPhone's renderer (8 megapixels), well below Android's 100 MB drawing limit. */
        const val MAX_PIXELS = 8_388_608
        const val MAX_PENDING = 16
    }

    fun release() {
        decoder.shutdownNow()
        bitmap?.recycle(); bitmap = null
    }
}
