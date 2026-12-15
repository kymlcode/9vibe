package cc.ninevibe.workspace

import org.json.JSONObject
import java.io.File
import java.util.UUID

/**
 * Each computer's workspace layout, one JSON file per computer next to the computer list. No secrets in here: block
 * kinds, terminal ids, folder paths, notes, port numbers and frames. A port of the iPhone `WorkspaceStore`.
 */
class WorkspaceStore(val directory: File, private val nowSeconds: () -> Long = { System.currentTimeMillis() / 1000 }) {
    fun file(computer: String) = File(directory, "${computer.lowercase()}.json")
    fun syncFile(computer: String) = File(directory, "${computer.lowercase()}.sync.json")

    /**
     * Null when there is none yet. A file that cannot be read (damaged, or written by a newer app) is moved aside as
     * `.corrupt-<time>.json` (never deleted, never silently overwritten) and null is returned, so the computer opens
     * with a fresh layout.
     */
    fun load(computer: String): Workspace? {
        val f = file(computer)
        if (!f.exists()) return null
        return try {
            Workspace.fromJson(JSONObject(f.readText()))
        } catch (_: Exception) {
            f.renameTo(File(directory, "${computer.lowercase()}.corrupt-${nowSeconds()}.json"))
            null
        }
    }

    fun save(workspace: Workspace, computer: String) = write(file(computer), workspace.toJson().toString())

    /** Per-computer sync metadata (revision, per-block timestamps, tombstones); an empty state when absent or damaged. */
    fun loadSyncState(computer: String): WorkspaceSyncState {
        val f = syncFile(computer)
        if (!f.exists()) return WorkspaceSyncState()
        return try { WorkspaceSyncState.fromJson(JSONObject(f.readText())) } catch (_: Exception) { WorkspaceSyncState() }
    }

    fun saveSyncState(state: WorkspaceSyncState, computer: String) = write(syncFile(computer), state.toJson().toString())

    /** What the phone remembers of its cloud vault: the revision it last saw and the bundle it last merged (no tails). */
    data class CloudVaultMetadata(val revision: Int = 0, val lastSyncedAt: Long? = null, val bundle: CloudWorkspaceBundle = CloudWorkspaceBundle())

    val cloudVaultFile get() = File(directory, "cloud-vault.json")

    /** Empty when absent or damaged: the next sync fetches the vault again. */
    fun loadCloudMetadata(): CloudVaultMetadata {
        val f = cloudVaultFile
        if (!f.exists()) return CloudVaultMetadata()
        return try {
            val o = JSONObject(f.readText())
            CloudVaultMetadata(o.optInt("revision", 0), if (o.has("lastSyncedAt") && !o.isNull("lastSyncedAt")) o.getLong("lastSyncedAt") else null,
                CloudWorkspaceBundle.fromJson(o.getJSONObject("bundle")))
        } catch (_: Exception) { CloudVaultMetadata() }
    }

    /** The computers' tails never reach the file: they are removed here, whatever the caller passes. */
    fun saveCloudMetadata(meta: CloudVaultMetadata) {
        val o = JSONObject().put("revision", meta.revision).put("bundle", meta.bundle.redactingSecrets().toJson())
        meta.lastSyncedAt?.let { o.put("lastSyncedAt", it) }
        write(cloudVaultFile, o.toString())
    }

    fun removeCloudMetadata() { cloudVaultFile.delete() }

    /** The computer was removed from this phone. */
    fun remove(computer: String) {
        file(computer).delete()
        syncFile(computer).delete()
    }

    /** Written beside, then moved over: a crash leaves the old file or the new one, never half of one. */
    private fun write(target: File, text: String) {
        directory.mkdirs()
        val temp = File(directory, "${target.name}.${UUID.randomUUID()}.tmp")
        temp.writeText(text)
        if (!temp.renameTo(target)) { temp.delete(); throw java.io.IOException("could not write ${target.name}") }
    }
}
