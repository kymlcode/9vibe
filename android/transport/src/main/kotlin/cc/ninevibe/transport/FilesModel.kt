package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException

/**
 * What the file browser shows: one folder at a time, one file at a time (the port of the iPhone's `FilesModel`). All strings from
 * the computer (names, paths, contents) are data: the screen shows them verbatim, never as markup or links.
 *
 * Single-threaded like [ConversationModel]-style models: call it from one dispatcher (the app's main one). [onChange] is called
 * after every change of what is shown. Failures are typed here; the screen turns them into words.
 */
class FilesModel(
    private val files: RemoteFiles,
    /** Turns downloaded picture bytes into something the screen can show; the platform's job. Throws when they are no picture. */
    private val decodeImage: suspend (ByteArray) -> ShownImage = { throw RemoteImage.DecodeError.Unreadable },
) {
    sealed class Failure {
        object NotConnected : Failure()
        object AccessDenied : Failure()
        object NotFound : Failure()
        /** A pipe, socket or device. */
        object NotAFile : Failure()
        object TimedOut : Failure()
        /** A download stopped part way (the computer went quiet, said it was done early, or sent frames that broke the rules). */
        object TransferFailed : Failure()
        /** The bytes arrived but are not a picture this phone can decode. */
        object BadImage : Failure()
        /** A file or folder with that name already exists. */
        object AlreadyExists : Failure()
        /** The supplied name is empty or contains path separators. */
        object InvalidName : Failure()
        /** The computer's own message, verbatim. */
        data class Host(val text: String) : Failure()
        object Other : Failure()
    }

    sealed class FolderState {
        object Loading : FolderState()
        data class Loaded(val listing: RemoteFiles.Listing) : FolderState()
        data class Failed(val failure: Failure) : FolderState()
    }

    sealed class TextState {
        object Loading : TextState()
        data class Loaded(val text: String) : TextState()
        /** Not an error: nothing to show as text, and why. */
        data class Unavail(val why: Unavailable) : TextState()
        data class Failed(val failure: Failure) : TextState()
    }

    /** What the file viewer shows. Everything in it was decoded or cut down to a bounded size before it got here. */
    sealed class Content {
        data class Text(val preview: TextPreview) : Content()
        data class Image(val image: ShownImage) : Content()
    }

    sealed class ViewState {
        object Loading : ViewState()
        /** A download is running; the total is what the computer declared. */
        data class Downloading(val received: Long, val total: Long) : ViewState()
        data class Loaded(val content: Content) : ViewState()
        data class Unavail(val why: Unavailable) : ViewState()
        /** The person stopped it. */
        object Cancelled : ViewState()
        data class Failed(val failure: Failure) : ViewState()
    }

    enum class SearchScope { Folder, Files, Code }

    var folder: FolderState = FolderState.Loading
        private set
    private val loadedListing: RemoteFiles.Listing? get() = (folder as? FolderState.Loaded)?.listing

    /**
     * Why the last attempt to open a folder failed, while the folder that was already showing stays on screen. Only a failure with
     * nothing to fall back to replaces the screen ([FolderState.Failed]).
     */
    var notice: Failure? = null
        set(value) { field = value; changed() }

    /** The last folder that loaded: where the screen returns to when the next one cannot be opened. */
    private var lastGood: RemoteFiles.Listing? = null

    /** The path asked for last (null = home); what Retry and refresh load. */
    var requested: String? = null
        private set

    var showHidden = false
        private set

    var fileSearchHits: List<RemoteFiles.FileSearchHit> = emptyList()
        private set
    var codeSearchResults: List<RemoteFiles.ContentSearchResult> = emptyList()
        private set
    var searching = false
        private set
    var searchError: Failure? = null
        private set
    private var searchGeneration = 0

    /** Bumped by every load. A reply for an older load (the person tapped folder A, then B) is dropped, not shown. */
    private var generation = 0

    var onChange: (() -> Unit)? = null
    private fun changed() { onChange?.invoke() }

    /** Opens a folder (null = home). Returns when the reply for THIS request has been handled or dropped. */
    suspend fun open(path: String?) {
        requested = path
        load(keepingWhatIsShown = false)
    }

    /** The same folder again: what is on screen stays until the new answer replaces it. */
    suspend fun reload() { load(keepingWhatIsShown = true) }

    suspend fun toggleHidden() {
        val before = showHidden
        showHidden = !showHidden
        // If the new list cannot be loaded the old one stays on screen, so the switch must not claim the new state.
        if (!load(keepingWhatIsShown = true)) { showHidden = before; changed() }
    }

    /** One level up, from the listing's own `parent` (the phone never edits paths). */
    suspend fun up() {
        val listing = loadedListing ?: return
        if (listing.isTop) return
        open(listing.parent)
    }

    // file management and editing

    suspend fun createItem(name: String, isFolder: Boolean): Boolean {
        val listing = loadedListing ?: run { notice = Failure.NotConnected; return false }
        val target = RemoteFiles.childPath(listing.path, name) ?: run { notice = Failure.InvalidName; return false }
        return attempt { files.createItem(target, isFolder) }
    }

    suspend fun rename(entry: RemoteFiles.Entry, newName: String): Boolean {
        val parent = RemoteFiles.parentPath(entry.path)
        val target = parent?.let { RemoteFiles.childPath(it, newName) } ?: run { notice = Failure.InvalidName; return false }
        if (target == entry.path) return true
        return attempt { files.renameItem(entry.path, target) }
    }

    suspend fun delete(entry: RemoteFiles.Entry): Boolean = attempt { files.deleteItem(entry.path) }

    /** Writes UTF-8 text back to [path] on the computer; returns null on success or the failure reason. */
    suspend fun saveText(path: String, content: String): Failure? {
        try {
            files.writeText(path, content)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return failure(e)
        }
        reload()
        return null
    }

    private suspend fun attempt(work: suspend () -> Unit): Boolean {
        try {
            work()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            notice = failure(e)
            return false
        }
        reload()
        return true
    }

    // project-wide search

    fun clearProjectSearch() {
        searchGeneration += 1
        searching = false
        searchError = null
        fileSearchHits = emptyList()
        codeSearchResults = emptyList()
        changed()
    }

    suspend fun runProjectSearch(query: String, scope: SearchScope, caseSensitive: Boolean = false) {
        val trimmed = query.trim()
        val workspace = loadedListing?.path
        if (scope == SearchScope.Folder || workspace == null || trimmed.isEmpty()) { clearProjectSearch(); return }
        if (scope == SearchScope.Files && trimmed.codePointCount(0, trimmed.length) < 2) {
            searchGeneration += 1
            searching = false
            searchError = null
            fileSearchHits = emptyList()
            changed()
            return
        }
        searchGeneration += 1
        val mine = searchGeneration
        searching = true
        searchError = null
        changed()
        try {
            if (scope == SearchScope.Files) {
                val hits = files.searchFiles(workspace, trimmed)
                if (mine != searchGeneration) return
                fileSearchHits = hits
                codeSearchResults = emptyList()
            } else {
                val results = files.searchInFiles(workspace, trimmed, caseSensitive)
                if (mine != searchGeneration) return
                codeSearchResults = results
                fileSearchHits = emptyList()
            }
            searching = false
            changed()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (mine != searchGeneration) return
            searching = false
            searchError = failure(e)
            fileSearchHits = emptyList()
            codeSearchResults = emptyList()
            changed()
        }
    }

    /** True unless this load failed. A load that was overtaken by a newer one counts as fine: the newer one decides. */
    private suspend fun load(keepingWhatIsShown: Boolean): Boolean {
        generation += 1
        val mine = generation
        // Navigating to another folder shows the spinner (another folder must not appear under the new folder's name); a refresh
        // of the same folder keeps what is on screen, unless there is nothing loaded to keep.
        if (!(keepingWhatIsShown && loadedListing != null)) { folder = FolderState.Loading; changed() }
        try {
            val listing = files.list(requested, showHidden)
            if (mine != generation) return true
            folder = FolderState.Loaded(listing)
            lastGood = listing
            notice = null
            changed()
            return true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (mine != generation) return true
            val failure = failure(e)
            val good = lastGood
            if (good != null) {
                // A folder the computer refuses (or that is gone) must not strand the person: stay where they were, say why.
                folder = FolderState.Loaded(good)
                requested = good.path
                notice = failure
            } else {
                folder = FolderState.Failed(failure)
            }
            changed()
            return false
        }
    }

    /** Reads one small text file for the viewer. Independent of the folder state, so going back keeps the listing. */
    suspend fun readText(entry: RemoteFiles.Entry): TextState {
        if (entry.kind != RemoteFiles.Kind.File) return TextState.Unavail(Unavailable.Binary)
        // No size means not a regular file (a pipe or a device): never ask the host to read it.
        if (entry.size == null) return TextState.Unavail(Unavailable.NotAFile)
        if (!entry.canPreview) return TextState.Unavail(Unavailable.TooLarge(entry.size))
        return try {
            TextState.Loaded(files.readText(entry.path).content)
        } catch (e: RemoteFiles.FileError.Binary) {
            TextState.Unavail(Unavailable.Binary)
        } catch (e: RemoteFiles.FileError.NotAFile) {
            TextState.Unavail(Unavailable.NotAFile)
        } catch (e: RemoteFiles.FileError.TooLarge) {
            TextState.Unavail(Unavailable.TooLarge(e.bytes))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            TextState.Failed(failure(e))
        }
    }

    /**
     * Opens one file for the viewer (the decisions live in [RemoteFiles.open], which the tests run). [control] is what the screen's
     * Cancel button and its disappearing act on: whatever the work was doing when they were used, the result is
     * [ViewState.Cancelled], never a loaded or failed state the person has already walked away from. [progress] is called on
     * the wire thread while bytes arrive: the screen posts it to its own.
     */
    suspend fun load(entry: RemoteFiles.Entry, control: OpenControl? = null, progress: ((received: Long, total: Long) -> Unit)? = null): ViewState =
        viewState(files.open(entry, control, progress, decodeImage))

    companion object {
        fun viewState(opened: Opened): ViewState = when (opened) {
            is Opened.Text -> ViewState.Loaded(Content.Text(opened.preview))
            is Opened.Image -> ViewState.Loaded(Content.Image(opened.image))
            is Opened.Unavail -> ViewState.Unavail(opened.why)
            Opened.Cancelled -> ViewState.Cancelled
            is Opened.Failed -> ViewState.Failed(failure(opened.error))
        }

        fun failure(error: Throwable): Failure = when (error) {
            is RemoteFiles.FileError.Stalled, is RemoteFiles.FileError.Incomplete, is RemoteFiles.FileError.BadTransfer -> Failure.TransferFailed
            is RemoteFiles.FileError.NotConnected -> Failure.NotConnected
            is RemoteFiles.FileError.AccessDenied -> Failure.AccessDenied
            is RemoteFiles.FileError.NotFound -> Failure.NotFound
            is RemoteFiles.FileError.BadImage -> Failure.BadImage
            is RemoteFiles.FileError.NotAFile -> Failure.NotAFile
            is RemoteFiles.FileError.AlreadyExists -> Failure.AlreadyExists
            is RemoteFiles.FileError.InvalidName -> Failure.InvalidName
            is RemoteFiles.FileError.Host -> Failure.Host(error.message ?: "")
            is RemoteFiles.FileError.TooLarge -> Failure.Other
            is HostError.Timeout -> Failure.TimedOut
            is HostError.NotAdmitted, is HostError.ConnectionLost -> Failure.NotConnected
            else -> Failure.Other
        }
    }
}
