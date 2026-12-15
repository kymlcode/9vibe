package cc.ninevibe.transport

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope

/**
 * What the port page shows and does, without the screen: the state of the iPhone's `PortPageView` (the port that is open, the
 * path bar, the allow-list with its listening dots, the dev servers the computer found, the error card and the orange banner).
 * Single-threaded like [FilesModel]: call it from one dispatcher (the app's main one); [onChange] runs after every change of
 * what is shown, and [onPick] tells the block which port and path it now holds (the layout keeps them).
 */
class PortPageModel(
    private val ports: RemotePort,
    port: Int?,
    path: String?,
    private val onPick: (port: Int?, path: String?) -> Unit,
) {
    var activePort: Int? = port
        private set
    /** The text of the path bar: what the person is typing, or the path of the page that is open. */
    var pathText: String = RemotePort.normalizePath(path)
        private set
    /**
     * The path the web view is told to load. It moves only when the page is meant to change (a port chosen, Return in the path bar,
     * the page's own navigation), never while the person is still typing in the bar.
     */
    var loadPath: String = pathText
        private set
    var allowedStatuses: List<RemotePort.PortStatus> = emptyList()
        private set
    var discoveredSites: List<RemotePort.LocalSite> = emptyList()
        private set
    var hostPort: Int? = null
        private set
    var loadingList = false
        private set
    var scanningSites = false
        private set
    /** Why the last call failed, shown in a red card on the setup page. */
    var errorMessage: String? = null
        private set
    /** Why a request or a navigation was refused: the orange banner above the page. */
    var blockedBanner: String? = null
        private set
    /** Bumped to load the page again (reload button, a new port, the path bar). */
    var reloadToken = 0
        private set
    var newPortInput = ""
        set(value) { field = value; changed() }

    var onChange: (() -> Unit)? = null
    private fun changed() { onChange?.invoke() }

    /** The page shows only for a port the computer lists as allowed (a port that was taken off the list falls back to the setup page). */
    val showsPage: Boolean get() = activePort?.let { p -> allowedStatuses.any { it.port == p } } == true

    /** The detected dev servers that are not on the allow-list yet (the port picker lists them under "Detected dev servers"). */
    val extraSites: List<RemotePort.LocalSite> get() = discoveredSites.filter { site -> allowedStatuses.none { it.port == site.port } }

    /** Typing in the path bar: the page does not move until the person submits. */
    fun editPath(text: String) { pathText = text; changed() }

    fun dismissBanner() { blockedBanner = null; changed() }

    /** A request or navigation of the page was refused (may arrive late, after the page was left). */
    fun blocked(message: String) { blockedBanner = message; changed() }

    /** The page finished loading `newPath` of [port] (a link, a redirect, a reload): the path bar and the block follow. */
    fun pathChanged(port: Int, newPath: String) {
        loadPath = newPath
        if (newPath == pathText) return
        pathText = newPath
        onPick(port, newPath)
        changed()
    }

    fun selectPort(port: Int) {
        errorMessage = null
        blockedBanner = null
        activePort = port
        val clean = RemotePort.normalizePath(pathText)
        pathText = clean
        loadPath = clean
        onPick(port, clean)
        reloadToken++
        changed()
    }

    /** Return in the path bar: use the cleaned path and load it. */
    fun submitPath() {
        val clean = RemotePort.normalizePath(pathText)
        pathText = clean
        loadPath = clean
        onPick(activePort, clean)
        reloadToken++
        changed()
    }

    /** "Manage ports…": back to the setup page. */
    fun managePorts() {
        activePort = null
        onPick(null, null)
        changed()
    }

    /** The reload button: loads the page again, or with no page open asks the computer for its ports. True when the page was reloaded. */
    fun reloadPage(): Boolean {
        if (activePort == null) return false
        reloadToken++
        changed()
        return true
    }

    private var generation = 0

    /** Asks for the allow-list and the dev servers at once. Only the newest ask is shown, whatever order the answers come in. */
    suspend fun refreshPorts() {
        val mine = ++generation
        loadingList = true
        scanningSites = true
        changed()
        try {
            coroutineScope {
                val sites = async { try { ports.discoverLocalSites() } catch (e: CancellationException) { throw e } catch (_: Exception) { null } }
                val list = try { Result.success(ports.list()) } catch (e: CancellationException) { throw e } catch (e: Exception) { Result.failure(e) }
                if (mine == generation) {
                    list.onSuccess { allowedStatuses = it.statuses; hostPort = it.hostPort; errorMessage = null }
                        .onFailure { errorMessage = RemotePort.describe(it) }
                    changed()
                }
                sites.await()?.let { if (mine == generation) { discoveredSites = it; changed() } }
            }
        } finally {
            if (mine == generation) { loadingList = false; scanningSites = false; changed() }
        }
    }

    /** "Open" beside the number field: a number the computer would refuse is reported without asking it. */
    suspend fun allowAndOpenInput() {
        val port = newPortInput.trim().toIntOrNull()
        if (port == null || !RemotePort.isValidPort(port)) {
            errorMessage = RemotePort.PortError.InvalidPort.message
            changed()
            return
        }
        newPortInput = ""
        allowAndOpen(port)
    }

    suspend fun allowAndOpen(port: Int) {
        errorMessage = null
        changed()
        try {
            ports.allow(port)
            refreshPorts()
            selectPort(port)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            errorMessage = RemotePort.describe(e)
            changed()
        }
    }

    suspend fun disallowPort(port: Int) {
        try {
            ports.disallow(port)
            if (activePort == port) {
                activePort = null
                onPick(null, null)
                changed()
            }
            refreshPorts()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            errorMessage = RemotePort.describe(e)
            changed()
        }
    }

    companion object {
        /** The ports of the "Common dev ports" row. */
        val QUICK_PORTS = listOf(3000, 5173, 8000, 8080, 8888)
    }
}
