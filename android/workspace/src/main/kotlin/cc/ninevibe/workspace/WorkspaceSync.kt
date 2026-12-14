package cc.ninevibe.workspace

import org.json.JSONObject
import java.util.UUID

/**
 * Persistent per-computer sync metadata kept beside the local workspace file. Tracks the last confirmed host revision,
 * layout edit time, per-block timestamps and deletion tombstones, so two devices editing offline or at once merge
 * deterministically without losing blocks or notes. A port of `VibeWorkspace/WorkspaceSync.swift`.
 */
data class WorkspaceSyncState(
    val revision: Int = 0,
    val layoutUpdatedAt: Long = 0,
    val blockTimestamps: Map<UUID, Long> = emptyMap(),
    val tombstones: Map<UUID, Long> = emptyMap(),
    /**
     * True once the user has modified this workspace locally (false on a pristine first layout, so a fresh device adopts
     * the host's synced layout instead of overriding it with an auto-bound placeholder).
     */
    val hasLocalEdits: Boolean = false,
) {
    /** Local file only (the host never sees it), so the maps are plain JSON objects. */
    fun toJson(): JSONObject = JSONObject().put("revision", revision).put("layoutUpdatedAt", layoutUpdatedAt)
        .put("blockTimestamps", mapJson(blockTimestamps)).put("tombstones", mapJson(tombstones)).put("hasLocalEdits", hasLocalEdits)

    companion object {
        private fun mapJson(m: Map<UUID, Long>) = JSONObject().also { o -> m.forEach { (k, v) -> o.put(k.toString().lowercase(), v) } }

        private fun readMap(o: JSONObject?): Map<UUID, Long> {
            o ?: return emptyMap()
            val out = LinkedHashMap<UUID, Long>()
            // A bad entry (an id that is no UUID, a value that is no number) is skipped; the rest stays.
            for (k in o.keys()) { val id = uuidOf(k) ?: continue; val v = (o.opt(k) as? Number)?.toLong() ?: continue; out[id] = v }
            return out
        }

        fun fromJson(o: JSONObject): WorkspaceSyncState {
            val revision = o.optInt("revision", 0)
            val layout = o.optLong("layoutUpdatedAt", 0)
            return WorkspaceSyncState(revision, layout, readMap(o.optJSONObject("blockTimestamps")), readMap(o.optJSONObject("tombstones")),
                if (o.has("hasLocalEdits")) o.getBoolean("hasLocalEdits") else revision > 0 || layout > 0)
        }
    }
}

/**
 * The document exchanged with the host (`workspace:get`, `workspace:set`, `workspace:updated`). Holds only blocks that
 * belong to this host (no computer id); blocks for another computer stay local on each client.
 */
data class WorkspaceSyncDocument(
    val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
    val revision: Int = 0,
    val updatedBy: String? = null,
    val layoutUpdatedAt: Long,
    val blockTimestamps: Map<String, Long>,
    val tombstones: Map<String, Long>,
    val workspace: Workspace,
) {
    fun toJson(): JSONObject {
        val o = JSONObject().put("schemaVersion", schemaVersion).put("revision", revision)
        updatedBy?.let { o.put("updatedBy", it) }
        o.put("layoutUpdatedAt", layoutUpdatedAt)
        o.put("blockTimestamps", JSONObject().also { m -> blockTimestamps.forEach { (k, v) -> m.put(k, v) } })
        o.put("tombstones", JSONObject().also { m -> tombstones.forEach { (k, v) -> m.put(k, v) } })
        o.put("workspace", workspace.toJson())
        return o
    }

    companion object {
        const val CURRENT_SCHEMA_VERSION = 1

        /** Throws when the document is not one (or holds a workspace this app cannot read). */
        fun fromJson(o: JSONObject): WorkspaceSyncDocument {
            fun longs(key: String): Map<String, Long> {
                val m = o.optJSONObject(key) ?: return emptyMap()
                val out = LinkedHashMap<String, Long>()
                // A malformed timestamp costs its own entry, not the document.
                for (k in m.keys()) (m.opt(k) as? Number)?.let { out[k] = it.toLong() }
                return out
            }
            return WorkspaceSyncDocument(
                o.optInt("schemaVersion", CURRENT_SCHEMA_VERSION), o.optInt("revision", 0), o.optStringOrNull("updatedBy"),
                o.getLong("layoutUpdatedAt"), longs("blockTimestamps"), longs("tombstones"), Workspace.fromJson(o.getJSONObject("workspace")),
            )
        }
    }
}

/** Pure per-block last-writer-wins workspace sync engine, shared by both apps and tested on its own. */
object WorkspaceSync {
    const val MAX_TOMBSTONES = 200
    const val TOMBSTONE_TTL_MS: Long = 30L * 24 * 60 * 60 * 1000

    data class MergeResult(
        val workspace: Workspace,
        val state: WorkspaceSyncState,
        /** True when the local workspace changed as a result of merging the remote document. */
        val changedLocally: Boolean,
        /** True when local edits or blocks won over the remote document and should be pushed back to the host. */
        val needsPush: Boolean,
    )

    /**
     * Updates the state's timestamps and tombstones by diffing primary-computer blocks (no computer id) and layout
     * properties between `old` and `new`.
     */
    fun recordChanges(old: Workspace, new: Workspace, state: WorkspaceSyncState, now: Long): WorkspaceSyncState {
        val oldPrimary = old.blocks.filter { it.computerId == null }.associateBy { it.id }
        val newPrimary = new.blocks.filter { it.computerId == null }.associateBy { it.id }
        val timestamps = state.blockTimestamps.toMutableMap()
        val tombstones = state.tombstones.toMutableMap()
        var structural = false
        for ((id, block) in newPrimary) {
            val prev = oldPrimary[id]
            if (prev != null) {
                if (prev.kind != block.kind) {
                    timestamps[id] = maxOf(timestamps[id] ?: 0, now)
                    tombstones.remove(id)
                }
            } else {
                timestamps[id] = maxOf(timestamps[id] ?: 0, now)
                tombstones.remove(id)
                structural = true
            }
        }
        for (id in oldPrimary.keys) if (id !in newPrimary) {
            tombstones[id] = maxOf(tombstones[id] ?: 0, now)
            timestamps.remove(id)
            structural = true
        }
        var layout = state.layoutUpdatedAt
        if (structural || old.mode != new.mode || old.tree != new.tree || old.tiledArrangement != new.tiledArrangement ||
            old.tiledSizing != new.tiledSizing || old.windows != new.windows || old.maximised != new.maximised || old.focused != new.focused) {
            layout = maxOf(layout, now)
        }
        return state.copy(layoutUpdatedAt = layout, blockTimestamps = timestamps, tombstones = pruneTombstones(tombstones, now))
    }

    /** A clean primary-only sync document ready to send to the primary computer's host. */
    fun extractPrimaryDocument(workspace: Workspace, state: WorkspaceSyncState, deviceId: String? = null, now: Long): WorkspaceSyncDocument {
        val primary = workspace.copy()
        for (b in workspace.blocks) if (b.computerId != null) primary.remove(b.id)
        val layoutTs = if (state.layoutUpdatedAt > 0) state.layoutUpdatedAt else now
        val tsMap = LinkedHashMap<String, Long>()
        for (b in primary.blocks) tsMap[b.id.toString().lowercase()] = state.blockTimestamps[b.id] ?: layoutTs
        val tombMap = LinkedHashMap<String, Long>()
        for ((id, ts) in pruneTombstones(state.tombstones, now)) tombMap[id.toString().lowercase()] = ts
        return WorkspaceSyncDocument(WorkspaceSyncDocument.CURRENT_SCHEMA_VERSION, state.revision, deviceId, layoutTs, tsMap, tombMap, primary)
    }

    /**
     * Merges a remote host document into the local workspace using per-block LWW and deletion tombstones. Blocks for a
     * secondary computer are kept locally, untouched.
     */
    fun merge(localWorkspace: Workspace, localState: WorkspaceSyncState, remoteDoc: WorkspaceSyncDocument, now: Long): MergeResult {
        val localPrimaryBlocks = localWorkspace.blocks.filter { it.computerId == null }
        val localSecondaryBlocks = localWorkspace.blocks.filter { it.computerId != null }
        val remotePrimaryBlocks = remoteDoc.workspace.blocks.filter { it.computerId == null }
        val remoteBlockTs = parseUuidMap(remoteDoc.blockTimestamps)
        val remoteTombstones = pruneTombstones(parseUuidMap(remoteDoc.tombstones), now)

        // A pristine device joining an existing synced host adopts the host's workspace instead of letting an
        // auto-bound placeholder clobber its focus and tabs.
        if (localState.revision == 0 && !localState.hasLocalEdits && remotePrimaryBlocks.isNotEmpty()) {
            val secondaryWindows = localSecondaryBlocks.mapNotNull { localWorkspace.window(it.id) }
            val adopted = rebuilt(remotePrimaryBlocks + localSecondaryBlocks, remoteDoc.workspace.mode, remoteDoc.workspace.tree,
                remoteDoc.workspace.windows + secondaryWindows, remoteDoc.workspace.maximised, remoteDoc.workspace.focused,
                remoteDoc.workspace.tiledArrangement, remoteDoc.workspace.tiledSizing)
            val livePrimary = adopted.blocks.filter { it.computerId == null }.map { it.id }.toSet()
            val adoptedTs = remoteBlockTs.filterKeys { it in livePrimary }.toMutableMap()
            for (id in livePrimary) if (id !in adoptedTs) adoptedTs[id] = remoteDoc.layoutUpdatedAt
            val next = WorkspaceSyncState(remoteDoc.revision, remoteDoc.layoutUpdatedAt, adoptedTs, remoteTombstones, false)
            return MergeResult(adopted, next, adopted != localWorkspace, false)
        }

        val localMap = localPrimaryBlocks.associateBy { it.id }
        val remoteMap = remotePrimaryBlocks.associateBy { it.id }
        val orderedIds = LinkedHashSet<UUID>().apply {
            addAll(remotePrimaryBlocks.map { it.id }); addAll(localPrimaryBlocks.map { it.id })
            addAll(remoteTombstones.keys); addAll(localState.tombstones.keys)
        }

        val surviving = mutableListOf<Block>()
        val nextBlockTs = LinkedHashMap<UUID, Long>()
        val nextTombstones = LinkedHashMap<UUID, Long>()
        for (id in orderedIds) {
            val localBlock = localMap[id]; val remoteBlock = remoteMap[id]
            val localEditTs = if (localBlock != null) localState.blockTimestamps[id] ?: localState.layoutUpdatedAt else 0L
            val remoteEditTs = if (remoteBlock != null) remoteBlockTs[id] ?: remoteDoc.layoutUpdatedAt else 0L
            val maxDel = maxOf(localState.tombstones[id] ?: 0L, remoteTombstones[id] ?: 0L)
            val maxEdit = maxOf(localEditTs, remoteEditTs)
            if (maxDel > 0 && maxDel >= maxEdit) { nextTombstones[id] = maxDel; continue }
            if (localBlock != null && remoteBlock != null) {
                // A strictly newer local edit beats the remote one; ties converge to the host's version.
                if (localEditTs > remoteEditTs) { surviving.add(localBlock); nextBlockTs[id] = localEditTs }
                else { surviving.add(remoteBlock); nextBlockTs[id] = remoteEditTs }
            } else if (localBlock != null) {
                surviving.add(localBlock); nextBlockTs[id] = localEditTs
            } else if (remoteBlock != null) {
                surviving.add(remoteBlock); nextBlockTs[id] = remoteEditTs
            }
        }
        val prunedTombstones = pruneTombstones(nextTombstones, now)

        val localLayoutNewer = localState.layoutUpdatedAt > remoteDoc.layoutUpdatedAt
        val layoutSource = if (localLayoutNewer) localWorkspace else remoteDoc.workspace
        // Keep the local structured arrangement and divider sizing when an older host stripped those optional fields
        // but kept the very same split tree.
        val preserveLegacy = !localLayoutNewer && remoteDoc.workspace.tiledArrangement == null &&
            remoteDoc.workspace.tiledSizing.isDefault && remoteDoc.workspace.tree == localWorkspace.tree
        val arrangement = if (preserveLegacy) localWorkspace.tiledArrangement else layoutSource.tiledArrangement
        val sizing = if (preserveLegacy) localWorkspace.tiledSizing else layoutSource.tiledSizing

        // Re-attach local secondary-computer blocks so multi-computer layouts stay intact.
        val secondaryWindows = localSecondaryBlocks.mapNotNull { localWorkspace.window(it.id) }
        val merged = rebuilt(surviving + localSecondaryBlocks, layoutSource.mode, layoutSource.tree, layoutSource.windows + secondaryWindows,
            layoutSource.maximised, layoutSource.focused, arrangement, sizing)

        val livePrimary = merged.blocks.filter { it.computerId == null }.map { it.id }.toSet()
        val next = WorkspaceSyncState(maxOf(localState.revision, remoteDoc.revision), maxOf(localState.layoutUpdatedAt, remoteDoc.layoutUpdatedAt),
            nextBlockTs.filterKeys { it in livePrimary }, prunedTombstones, localState.hasLocalEdits)

        // Compare the merged primary view with the remote one to know whether local won anything the host must hear about.
        val mergedPrimary = extractPrimaryDocument(merged, next, now = now)
        val remoteNormalized = rebuilt(remotePrimaryBlocks, remoteDoc.workspace.mode, remoteDoc.workspace.tree, remoteDoc.workspace.windows,
            remoteDoc.workspace.maximised, remoteDoc.workspace.focused, remoteDoc.workspace.tiledArrangement, remoteDoc.workspace.tiledSizing)
        val needsPush = mergedPrimary.workspace != remoteNormalized || prunedTombstones != remoteTombstones
        return MergeResult(merged, next, merged != localWorkspace, needsPush)
    }

    private fun parseUuidMap(raw: Map<String, Long>): Map<UUID, Long> {
        val out = LinkedHashMap<UUID, Long>()
        for ((k, v) in raw) if (v > 0) uuidOf(k)?.let { out[it] = maxOf(out[it] ?: 0, v) }
        return out
    }

    private fun pruneTombstones(map: Map<UUID, Long>, now: Long): Map<UUID, Long> {
        val cutoff = if (now > TOMBSTONE_TTL_MS) now - TOMBSTONE_TTL_MS else 0L
        val live = map.filter { it.value >= cutoff }
        if (live.size <= MAX_TOMBSTONES) return live
        val kept = live.entries.sortedWith(compareByDescending<Map.Entry<UUID, Long>> { it.value }.thenBy { it.key.toString().uppercase() }).take(MAX_TOMBSTONES)
        return kept.associate { it.key to it.value }
    }

    /** Assembles a repaired workspace from merged blocks and layout. */
    internal fun rebuilt(
        blocks: List<Block>, mode: Workspace.Mode, tree: SplitNode?, windows: List<Workspace.Window>, maximised: UUID?, focused: UUID?,
        tiledArrangement: Workspace.Arrangement? = null, tiledSizing: TiledSizing = TiledSizing(),
    ): Workspace = Workspace(mode).also { it.replaceContents(blocks, tree, windows, maximised, focused, tiledArrangement, tiledSizing) }
}
