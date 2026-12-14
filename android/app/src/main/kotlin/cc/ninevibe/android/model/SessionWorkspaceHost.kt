package cc.ninevibe.android.model

import cc.ninevibe.transport.RemoteWorkspaceSync
import cc.ninevibe.workspace.FetchedDocument
import cc.ninevibe.workspace.HostFolder
import cc.ninevibe.workspace.HostSyncFailure
import cc.ninevibe.workspace.HostTerminal
import cc.ninevibe.workspace.PushedDocument
import cc.ninevibe.workspace.WorkspaceHost
import org.json.JSONObject

/** One [ComputerSession] as the workspace sees a computer: its terminals and folders, and `workspace:get` / `workspace:set`. */
class SessionWorkspaceHost(private val session: ComputerSession) : WorkspaceHost {
    private val sync = RemoteWorkspaceSync { session.liveConnection }

    override val isConnected: Boolean get() = session.phase == Phase.Connected
    override val deviceId: String get() = session.deviceId
    override val terminals: List<HostTerminal>
        get() = session.hostTerminals.map { HostTerminal(it.id, it.workspaceId, it.workspacePath, it.cwd) }
    override val folders: List<HostFolder>
        get() = session.folders.map { HostFolder(it.id, it.name, it.path) }

    override suspend fun fetch(): FetchedDocument = translate { sync.fetch().let { FetchedDocument(it.exists, it.revision, it.doc) } }

    override suspend fun push(baseRevision: Int, doc: JSONObject): PushedDocument =
        translate { sync.push(doc, baseRevision).let { PushedDocument(it.revision, it.doc) } }

    override suspend fun createTerminal(workspaceId: String?, folderPath: String?): String? = session.createTerminal(workspaceId, folderPath)

    override suspend fun reorderTerminals(ids: List<String>) = session.reorderTerminals(ids)

    private inline fun <T> translate(call: () -> T): T = try {
        call()
    } catch (e: RemoteWorkspaceSync.SyncError.NotConnected) {
        throw HostSyncFailure.NotConnected
    } catch (e: RemoteWorkspaceSync.SyncError.InvalidPayload) {
        throw HostSyncFailure.InvalidPayload
    } catch (e: RemoteWorkspaceSync.SyncError.HostRefused) {
        throw HostSyncFailure.Refused(e.message ?: "refused")
    }
}
