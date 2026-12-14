package cc.ninevibe.android.files

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import androidx.core.content.FileProvider
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Hands text or a picture from the computer to the phone's share sheet (the iPhone's `ShareLink`). Nothing is kept: the files are
 * made in the cache folder only so another app can read them, and the folder is cleared before the next share. The work on files
 * (clearing the folder, compressing a picture, writing a long text) runs off the main thread; one share at a time, so two taps
 * cannot clear each other's file. Call from the main thread; the chooser opens there.
 */
internal object Sharing {
    private const val DIR = "shared"
    /** What an intent can carry safely (the binder allows about 1 MB for everything in flight); longer text goes as a file. */
    private const val INLINE_LIMIT = 60_000

    private val lock = Mutex()

    suspend fun shareText(context: Context, name: String, text: String) {
        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, name)
        if (text.length <= INLINE_LIMIT) {
            send.putExtra(Intent.EXTRA_TEXT, text)
        } else {
            val uri = write(context, safeName(name).ifEmpty { "file" } + ".txt") { it.writeText(text) }
            send.putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(send, null))
    }

    suspend fun shareImage(context: Context, name: String, bitmap: Bitmap) {
        val base = safeName(name).substringBeforeLast('.').ifEmpty { "image" }
        val uri = write(context, "$base.png") { file -> file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) } }
        val send = Intent(Intent.ACTION_SEND).setType("image/png").putExtra(Intent.EXTRA_STREAM, uri).putExtra(Intent.EXTRA_SUBJECT, name)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(Intent.createChooser(send, null))
    }

    private suspend fun write(context: Context, fileName: String, fill: (File) -> Unit): android.net.Uri = lock.withLock {
        withContext(Dispatchers.IO) {
            val dir = File(context.cacheDir, DIR)
            dir.deleteRecursively()
            dir.mkdirs()
            val file = File(dir, fileName)
            fill(file)
            FileProvider.getUriForFile(context, "${context.packageName}.files", file)
        }
    }

    /** A name from the computer is data: only plain characters reach the cache folder. */
    private fun safeName(name: String): String = name.map { if (it.isLetterOrDigit() || it == '.' || it == '-' || it == '_') it else '_' }.joinToString("").take(80).trim('.')
}
