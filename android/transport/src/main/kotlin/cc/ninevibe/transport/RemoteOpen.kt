package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive

/** Why a file cannot be shown. Not an error: nothing is wrong, there is just nothing to show. */
sealed class Unavailable {
    object Binary : Unavailable()
    /** A pipe, socket or device. */
    object NotAFile : Unavailable()
    /** [bytes] is null when the computer did not say. */
    data class TooLarge(val bytes: Long?) : Unavailable()
}

sealed class Opened {
    data class Text(val preview: TextPreview) : Opened()
    data class Image(val image: ShownImage) : Opened()
    data class Unavail(val why: Unavailable) : Opened()
    /** The person pressed Cancel, or left the screen. Whatever else happened, nothing is shown. */
    object Cancelled : Opened()
    data class Failed(val error: Throwable) : Opened()
}

/**
 * Set from the screen; read when the work ends. A Cancel tap that races the end of the work (the last frame was already in, the
 * picture was being decoded, the download had just failed) must still end in [Opened.Cancelled], never in a screen that waits
 * for something that is no longer running.
 */
class OpenControl {
    enum class Request { None, Cancel, Leave }

    @Volatile var request: Request = Request.None
        private set

    /** The person pressed Cancel. */
    fun cancel() { if (request == Request.None) request = Request.Cancel }

    /** The screen went away: the result has no one to show it to. */
    fun leave() { request = Request.Leave }

    val leftScreen: Boolean get() = request == Request.Leave
}

/**
 * Opens [entry] for the viewer: a small text file with one request, anything else that is a regular file up to
 * [RemoteFiles.DOWNLOAD_LIMIT] by download. [control] is how the screen stops it; cancelling the calling coroutine has the same
 * effect on the transfer. [decodeImage] turns downloaded picture bytes into something the screen can show (the platform's job);
 * it throws when the bytes are no picture.
 */
suspend fun RemoteFiles.open(
    entry: RemoteFiles.Entry,
    control: OpenControl? = null,
    progress: ((received: Long, total: Long) -> Unit)? = null,
    decodeImage: suspend (ByteArray) -> ShownImage,
): Opened {
    val result = openUnchecked(entry, progress, decodeImage)
    if (control != null && control.request != OpenControl.Request.None) return Opened.Cancelled
    if (!currentCoroutineContext().isActive) return Opened.Cancelled
    return result
}

private suspend fun RemoteFiles.openUnchecked(entry: RemoteFiles.Entry, progress: ((Long, Long) -> Unit)?, decodeImage: suspend (ByteArray) -> ShownImage): Opened {
    if (entry.kind != RemoteFiles.Kind.File) return Opened.Unavail(Unavailable.Binary)
    val size = entry.size ?: return Opened.Unavail(Unavailable.NotAFile)      // a pipe or a device: never read
    if (entry.isImage) {
        if (!entry.canDownload) return Opened.Unavail(Unavailable.TooLarge(size))
        return fetch(entry, asImage = true, progress, decodeImage)
    }
    if (entry.canPreview) {
        try {
            val text = readText(entry.path).content
            val bytes = text.toByteArray(Charsets.UTF_8).size
            return Opened.Text(TextPreview(text, bytes, bytes))
        } catch (e: RemoteFiles.FileError.TooLarge) {
            // It grew past 64 KiB (or past the host's 1 MiB read limit) since the listing: download it instead.
        } catch (e: RemoteFiles.FileError.Binary) {
            return Opened.Unavail(Unavailable.Binary)
        } catch (e: RemoteFiles.FileError.NotAFile) {
            return Opened.Unavail(Unavailable.NotAFile)
        } catch (e: CancellationException) {
            return Opened.Cancelled
        } catch (e: Exception) {
            return Opened.Failed(e)
        }
    }
    if (!entry.canDownload) return Opened.Unavail(Unavailable.TooLarge(size))
    return fetch(entry, asImage = false, progress, decodeImage)
}

private suspend fun RemoteFiles.fetch(entry: RemoteFiles.Entry, asImage: Boolean, progress: ((Long, Long) -> Unit)?, decodeImage: suspend (ByteArray) -> ShownImage): Opened {
    try {
        val download = download(entry.path, onProgress = progress)
        if (asImage) {
            return try { Opened.Image(decodeImage(download.data)) } catch (e: CancellationException) { throw e } catch (_: Exception) { Opened.Failed(RemoteFiles.FileError.BadImage) }
        }
        return try { Opened.Text(RemoteText.textPreview(download.data)) } catch (_: RemoteFiles.FileError.Binary) { Opened.Unavail(Unavailable.Binary) }
    } catch (e: CancellationException) {
        return Opened.Cancelled
    } catch (e: RemoteFiles.FileError.NotAFile) {
        return Opened.Unavail(Unavailable.NotAFile)
    } catch (e: RemoteFiles.FileError.TooLarge) {
        return Opened.Unavail(Unavailable.TooLarge(e.bytes))
    } catch (e: Exception) {
        return Opened.Failed(e)
    }
}
