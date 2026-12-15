package cc.ninevibe.workspace

import org.json.JSONObject
import java.util.UUID

/**
 * Cross-computer workspace sync through the end-to-end encrypted cloud vault; a port of `CloudWorkspaceSync.swift`.
 * The JSON shapes are those Swift's synthesized Codable writes, so a vault written on an iPhone reads here and back.
 *
 * Unlike the per-host document (`WorkspaceSyncDocument`, which leaves out blocks of other computers), the bundle maps every
 * computer by its stable key (the key HEAD), so multi-computer workspaces, port pages, notes and layouts follow the person
 * to every device, also while a computer is off.
 */
data class CloudWorkspaceEntry(
    val layoutUpdatedAt: Long,
    val blockTimestamps: Map<String, Long>,
    val tombstones: Map<String, Long>,
    /** `block id (lower case)` to the key HEAD of the computer the block belongs to, for blocks of another computer. */
    val secondaryComputerKeys: Map<String, String>,
    /** Blocks of the primary computer have no computer id; those of another carry the id derived from their key. */
    val workspace: Workspace,
) {
    fun toJson(): JSONObject = JSONObject().put("layoutUpdatedAt", layoutUpdatedAt)
        .put("blockTimestamps", longsJson(blockTimestamps)).put("tombstones", longsJson(tombstones))
        .put("secondaryComputerKeys", JSONObject().also { o -> secondaryComputerKeys.forEach { (k, v) -> o.put(k, v) } })
        .put("workspace", workspace.toJson())

    companion object {
        fun fromJson(o: JSONObject) = CloudWorkspaceEntry(
            o.getLong("layoutUpdatedAt"), readLongs(o.optJSONObject("blockTimestamps")), readLongs(o.optJSONObject("tombstones")),
            o.optJSONObject("secondaryComputerKeys")?.let { m -> m.keys().asSequence().mapNotNull { k -> (m.opt(k) as? String)?.let { k to it } }.toMap() } ?: emptyMap(),
            Workspace.fromJson(o.getJSONObject("workspace")),
        )
    }
}

/** One saved computer inside the vault, so a second phone that scans the sync key gets the whole list. */
data class CloudComputerRecord(
    val apiKeyHead: String,
    val name: String,
    /** Milliseconds; the name is last-writer-wins on this, apart from the rest of the record. */
    val nameUpdatedAt: Long,
    val serverUrl: String,
    val hostX25519: String? = null,
    val hostEd25519: String? = null,
    val backendUrl: String? = null,
    /** In the encrypted vault payload only; every copy written to disk is [redactingSecrets]. */
    val apiKeyTail: String? = null,
    val updatedAt: Long,
) {
    fun redactingSecrets() = copy(apiKeyTail = null)

    /** Never the tail. */
    override fun toString() = "CloudComputerRecord(apiKeyHead=$apiKeyHead, name=$name, tail=${if (apiKeyTail == null) "none" else "•••"})"

    fun toJson(): JSONObject = JSONObject().put("apiKeyHead", apiKeyHead).put("name", name).put("nameUpdatedAt", nameUpdatedAt).put("serverURL", serverUrl)
        .also { o ->
            hostX25519?.let { o.put("hostX25519", it) }; hostEd25519?.let { o.put("hostEd25519", it) }
            backendUrl?.let { o.put("backendURL", it) }; apiKeyTail?.let { o.put("apiKeyTail", it) }
        }.put("updatedAt", updatedAt)

    companion object {
        fun fromJson(o: JSONObject) = CloudComputerRecord(
            o.getString("apiKeyHead"), o.getString("name"), o.getLong("nameUpdatedAt"), o.getString("serverURL"),
            o.optStringOrNull("hostX25519"), o.optStringOrNull("hostEd25519"), o.optStringOrNull("backendURL"), o.optStringOrNull("apiKeyTail"), o.getLong("updatedAt"),
        )
    }
}

data class CloudWorkspaceBundle(
    val schemaVersion: Int = CURRENT_SCHEMA_VERSION,
    val updatedAt: Long = 0,
    val updatedBy: String? = null,
    /** By the key HEAD of each primary computer. */
    val entries: Map<String, CloudWorkspaceEntry> = emptyMap(),
    val computers: Map<String, CloudComputerRecord> = emptyMap(),
    /** Computer key HEAD to the time (ms) it was deleted. */
    val computerTombstones: Map<String, Long> = emptyMap(),
) {
    /** A copy with every `apiKeyTail` removed: what may be written to a file on the phone. */
    fun redactingSecrets() = copy(computers = computers.mapValues { it.value.redactingSecrets() })

    fun toJson(): JSONObject = JSONObject().put("schemaVersion", schemaVersion).put("updatedAt", updatedAt)
        .also { o -> updatedBy?.let { o.put("updatedBy", it) } }
        .put("entries", JSONObject().also { m -> entries.forEach { (k, v) -> m.put(k, v.toJson()) } })
        .put("computers", JSONObject().also { m -> computers.forEach { (k, v) -> m.put(k, v.toJson()) } })
        .put("computerTombstones", longsJson(computerTombstones))

    companion object {
        const val CURRENT_SCHEMA_VERSION = 2

        /** Fields a version-1 bundle lacks read as empty. Throws when the bundle is not one. */
        fun fromJson(o: JSONObject): CloudWorkspaceBundle {
            fun <T> objects(key: String, read: (JSONObject) -> T): Map<String, T> {
                val m = o.optJSONObject(key) ?: return emptyMap()
                val out = LinkedHashMap<String, T>()
                for (k in m.keys()) out[k] = read(m.getJSONObject(k))
                return out
            }
            return CloudWorkspaceBundle(
                o.optInt("schemaVersion", 1), o.optLong("updatedAt", 0), o.optStringOrNull("updatedBy"),
                objects("entries", CloudWorkspaceEntry::fromJson), objects("computers", CloudComputerRecord::fromJson), readLongs(o.optJSONObject("computerTombstones")),
            )
        }
    }
}

private fun longsJson(m: Map<String, Long>) = JSONObject().also { o -> m.forEach { (k, v) -> o.put(k, v) } }

private fun readLongs(o: JSONObject?): Map<String, Long> {
    o ?: return emptyMap()
    val out = LinkedHashMap<String, Long>()
    for (k in o.keys()) (o.opt(k) as? Number)?.let { out[k] = it.toLong() }
    return out
}

object CloudWorkspaceSync {
    data class MergeResult(
        val bundle: CloudWorkspaceBundle,
        /** The merge differs from the local bundle: the remote one contributed. */
        val changedLocally: Boolean,
        /** The merge differs from the remote bundle: local edits won and must be pushed. */
        val needsPush: Boolean,
    )

    /**
     * The same UUID on every device for one computer key, so blocks of another computer agree although each phone gives its
     * own random id to the same computer. FNV-1a over 128 bits written as an RFC 4122 version-5 style UUID.
     */
    fun portableComputerId(computerKey: String): String {
        val input = "9vibe-computer-v1:${computerKey.lowercase()}".toByteArray(Charsets.UTF_8)
        var h1 = 0xcbf29ce484222325uL.toLong()
        var h2 = 0x84222325cbf29ce4uL.toLong()
        val prime = 0x100000001b3L
        for ((idx, b) in input.withIndex()) {
            val v = b.toLong() and 0xff
            h1 = (h1 xor v) * prime
            h2 = (h2 xor (v + idx.toLong() * 31)) * prime
        }
        val bytes = ByteArray(16)
        for (i in 0 until 8) { bytes[i] = (h1 ushr (56 - 8 * i)).toByte(); bytes[8 + i] = (h2 ushr (56 - 8 * i)).toByte() }
        bytes[6] = ((bytes[6].toInt() and 0x0f) or 0x50).toByte()
        bytes[8] = ((bytes[8].toInt() and 0x3f) or 0x80).toByte()
        var msb = 0L; var lsb = 0L
        for (i in 0 until 8) { msb = (msb shl 8) or (bytes[i].toLong() and 0xff); lsb = (lsb shl 8) or (bytes[8 + i].toLong() and 0xff) }
        return UUID(msb, lsb).toString().uppercase()
    }

    /** This phone's workspace (its own computer ids) as a portable entry: blocks of another computer keyed by that computer's HEAD. */
    fun exportEntry(workspace: Workspace, state: WorkspaceSyncState, localIdToComputerKey: Map<String, String>, now: Long): CloudWorkspaceEntry {
        val keyOf = localIdToComputerKey.mapKeys { it.key.lowercase() }
        val secondary = LinkedHashMap<String, String>()
        val portable = mutableListOf<Block>()
        for (block in workspace.blocks) {
            var b = block
            val cid = block.computerId
            if (cid != null) {
                val key = keyOf[cid.lowercase()] ?: continue      // a computer that is gone from this phone: its blocks stay out
                b = block.copy(computerId = portableComputerId(key))
                secondary[block.id.toString().lowercase()] = key
            }
            portable += b
        }
        val portableWorkspace = WorkspaceSync.rebuilt(portable, workspace.mode, workspace.tree, workspace.windows, workspace.maximised, workspace.focused,
            workspace.tiledArrangement, workspace.tiledSizing)
        val layoutTs = if (state.layoutUpdatedAt > 0) state.layoutUpdatedAt else now
        val ts = LinkedHashMap<String, Long>()
        for (b in portableWorkspace.blocks) ts[b.id.toString().lowercase()] = state.blockTimestamps[b.id] ?: layoutTs
        val tombs = LinkedHashMap<String, Long>()
        for ((id, t) in state.tombstones) if (t > 0) tombs[id.toString().lowercase()] = t
        return CloudWorkspaceEntry(layoutTs, ts, tombs, secondary, portableWorkspace)
    }

    /**
     * A portable entry as a workspace of this phone, with its own computer ids. Blocks of a computer that is not paired here
     * are left off the screen without a tombstone, so they stay in the vault for the other devices.
     */
    fun importEntry(entry: CloudWorkspaceEntry, computerKeyToLocalId: Map<String, String>): Pair<Workspace, WorkspaceSyncState> {
        val local = mutableListOf<Block>()
        for (block in entry.workspace.blocks) {
            var b = block
            if (block.computerId != null) {
                val key = entry.secondaryComputerKeys[block.id.toString().lowercase()] ?: continue
                val localId = computerKeyToLocalId[key] ?: continue
                b = block.copy(computerId = localId)
            }
            local += b
        }
        val w = entry.workspace
        val workspace = WorkspaceSync.rebuilt(local, w.mode, w.tree, w.windows, w.maximised, w.focused, w.tiledArrangement, w.tiledSizing)
        val live = workspace.blocks.map { it.id }.toSet()
        val blockTs = LinkedHashMap<UUID, Long>()
        for ((k, v) in entry.blockTimestamps) if (v > 0) uuidOf(k)?.let { if (it in live) blockTs[it] = v }
        val tombs = LinkedHashMap<UUID, Long>()
        for ((k, v) in entry.tombstones) if (v > 0) uuidOf(k)?.let { tombs[it] = v }
        return workspace to WorkspaceSyncState(0, entry.layoutUpdatedAt, blockTs, tombs, true)
    }

    /** Per-block and per-computer last-writer-wins, with deletion tombstones; deterministic. */
    fun merge(local: CloudWorkspaceBundle, remote: CloudWorkspaceBundle, now: Long): MergeResult {
        val mergedEntries = LinkedHashMap<String, CloudWorkspaceEntry>()
        for (key in (local.entries.keys + remote.entries.keys).sorted()) {
            val l = local.entries[key]; val r = remote.entries[key]
            mergedEntries[key] = when {
                l != null && r != null -> mergeEntry(l, r, now)
                l != null -> l
                else -> r!!
            }
        }
        val localTombs = pruneStringTombstones(local.computerTombstones, now)
        val remoteTombs = pruneStringTombstones(remote.computerTombstones, now)
        val mergedComputers = LinkedHashMap<String, CloudComputerRecord>()
        val mergedTombs = LinkedHashMap<String, Long>()
        for (key in (local.computers.keys + remote.computers.keys + localTombs.keys + remoteTombs.keys).sorted()) {
            val l = local.computers[key]; val r = remote.computers[key]
            val maxDel = maxOf(localTombs[key] ?: 0, remoteTombs[key] ?: 0)
            val maxTouch = maxOf(l?.let { maxOf(it.updatedAt, it.nameUpdatedAt) } ?: 0, r?.let { maxOf(it.updatedAt, it.nameUpdatedAt) } ?: 0)
            if (maxDel > 0 && maxDel >= maxTouch) {
                mergedTombs[key] = maxDel
                mergedEntries.remove(key)
                continue
            }
            when {
                l != null && r != null -> mergedComputers[key] = mergeComputer(l, r)
                l != null -> mergedComputers[key] = l
                r != null -> mergedComputers[key] = r
            }
        }
        val merged = CloudWorkspaceBundle(
            CloudWorkspaceBundle.CURRENT_SCHEMA_VERSION, maxOf(local.updatedAt, remote.updatedAt),
            if (local.updatedAt > remote.updatedAt) local.updatedBy else remote.updatedBy,
            mergedEntries, mergedComputers, pruneStringTombstones(mergedTombs, now),
        )
        val changedLocally = merged.entries != local.entries || merged.computers != local.computers || merged.computerTombstones != local.computerTombstones
        val needsPush = merged.entries != remote.entries || merged.computers != remote.computers || merged.computerTombstones != remote.computerTombstones
        return MergeResult(merged, changedLocally, needsPush)
    }

    private fun mergeComputer(local: CloudComputerRecord, remote: CloudComputerRecord): CloudComputerRecord {
        val localIsBase = local.updatedAt >= remote.updatedAt
        val base = if (localIsBase) local else remote
        val other = if (localIsBase) remote else local
        var out = base
        if (remote.nameUpdatedAt > local.nameUpdatedAt) out = out.copy(name = remote.name, nameUpdatedAt = remote.nameUpdatedAt)
        else if (local.nameUpdatedAt > remote.nameUpdatedAt) out = out.copy(name = local.name, nameUpdatedAt = local.nameUpdatedAt)
        // A newer record that left out the pinned keys, the backend or the tail does not erase them.
        if (out.hostX25519 == null) out = out.copy(hostX25519 = other.hostX25519)
        if (out.hostEd25519 == null) out = out.copy(hostEd25519 = other.hostEd25519)
        if (out.backendUrl == null) out = out.copy(backendUrl = other.backendUrl)
        if (out.apiKeyTail.isNullOrEmpty()) out = out.copy(apiKeyTail = other.apiKeyTail)
        return out.copy(updatedAt = maxOf(local.updatedAt, remote.updatedAt))
    }

    private fun pruneStringTombstones(map: Map<String, Long>, now: Long): Map<String, Long> {
        val cutoff = if (now > WorkspaceSync.TOMBSTONE_TTL_MS) now - WorkspaceSync.TOMBSTONE_TTL_MS else 0L
        val live = map.filter { it.value > 0 && it.value >= cutoff }
        if (live.size <= WorkspaceSync.MAX_TOMBSTONES) return live
        return live.entries.sortedWith(compareByDescending<Map.Entry<String, Long>> { it.value }.thenBy { it.key }).take(WorkspaceSync.MAX_TOMBSTONES).associate { it.key to it.value }
    }

    /** Two entries of the same primary computer, blocks of both primary and secondary computers included. */
    fun mergeEntry(local: CloudWorkspaceEntry, remote: CloudWorkspaceEntry, now: Long): CloudWorkspaceEntry {
        val localMap = local.workspace.blocks.associateBy { it.id }
        val remoteMap = remote.workspace.blocks.associateBy { it.id }
        val localTs = parseUuidMap(local.blockTimestamps)
        val remoteTs = parseUuidMap(remote.blockTimestamps)
        val localTombs = pruneTombstones(parseUuidMap(local.tombstones), now)
        val remoteTombs = pruneTombstones(parseUuidMap(remote.tombstones), now)
        val ordered = LinkedHashSet<UUID>().apply {
            addAll(remote.workspace.blocks.map { it.id }); addAll(local.workspace.blocks.map { it.id })
            addAll(remoteTombs.keys); addAll(localTombs.keys)
        }
        val surviving = mutableListOf<Block>()
        val nextTs = LinkedHashMap<String, Long>()
        val nextTombs = LinkedHashMap<UUID, Long>()
        val nextSecondary = LinkedHashMap<String, String>()
        for (id in ordered) {
            val keyStr = id.toString().lowercase()
            val lb = localMap[id]; val rb = remoteMap[id]
            val lEdit = if (lb != null) localTs[id] ?: local.layoutUpdatedAt else 0L
            val rEdit = if (rb != null) remoteTs[id] ?: remote.layoutUpdatedAt else 0L
            val maxDel = maxOf(localTombs[id] ?: 0, remoteTombs[id] ?: 0)
            if (maxDel > 0 && maxDel >= maxOf(lEdit, rEdit)) { nextTombs[id] = maxDel; continue }
            val chosen: Block; val chosenTs: Long; val fromLocal: Boolean
            if (lb != null && rb != null) {
                if (lEdit > rEdit) { chosen = lb; chosenTs = lEdit; fromLocal = true } else { chosen = rb; chosenTs = rEdit; fromLocal = false }
            } else if (lb != null) { chosen = lb; chosenTs = lEdit; fromLocal = true }
            else if (rb != null) { chosen = rb; chosenTs = rEdit; fromLocal = false }
            else continue
            surviving += chosen
            nextTs[keyStr] = chosenTs
            if (chosen.computerId != null) {
                val first = if (fromLocal) local.secondaryComputerKeys[keyStr] else remote.secondaryComputerKeys[keyStr]
                (first ?: local.secondaryComputerKeys[keyStr] ?: remote.secondaryComputerKeys[keyStr])?.let { nextSecondary[keyStr] = it }
            }
        }
        val prunedTombs = pruneTombstones(nextTombs, now)
        val src = if (local.layoutUpdatedAt > remote.layoutUpdatedAt) local.workspace else remote.workspace
        val workspace = WorkspaceSync.rebuilt(surviving, src.mode, src.tree, src.windows, src.maximised, src.focused, src.tiledArrangement, src.tiledSizing)
        val liveKeys = workspace.blocks.map { it.id.toString().lowercase() }.toSet()
        return CloudWorkspaceEntry(
            maxOf(local.layoutUpdatedAt, remote.layoutUpdatedAt),
            nextTs.filterKeys { it in liveKeys }, prunedTombs.mapKeys { it.key.toString().lowercase() },
            nextSecondary.filterKeys { it in liveKeys }, workspace,
        )
    }

    private fun parseUuidMap(raw: Map<String, Long>): Map<UUID, Long> {
        val out = LinkedHashMap<UUID, Long>()
        for ((k, v) in raw) if (v > 0) uuidOf(k)?.let { out[it] = maxOf(out[it] ?: 0, v) }
        return out
    }

    private fun pruneTombstones(map: Map<UUID, Long>, now: Long): Map<UUID, Long> {
        val cutoff = if (now > WorkspaceSync.TOMBSTONE_TTL_MS) now - WorkspaceSync.TOMBSTONE_TTL_MS else 0L
        val live = map.filter { it.value >= cutoff }
        if (live.size <= WorkspaceSync.MAX_TOMBSTONES) return live
        return live.entries.sortedWith(compareByDescending<Map.Entry<UUID, Long>> { it.value }.thenBy { it.key.toString().uppercase() }).take(WorkspaceSync.MAX_TOMBSTONES).associate { it.key to it.value }
    }
}
