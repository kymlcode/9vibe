import Foundation

/// Stage 4b cross-computer workspace sync payload stored encrypted in the backend sync vault.
///
/// Unlike Stage 4a (`WorkspaceSyncDocument`, which lives on one host and excludes secondary-computer blocks),
/// `CloudWorkspaceBundle` maps every computer by its stable cross-device `computerKey` (`apiKeyHead`) so
/// multi-computer workspaces (Stage 2), port pages, notes, and layouts sync seamlessly across all of a user's
/// phones/iPads — even when individual computers are offline.
public struct CloudWorkspaceEntry: Codable, Equatable, Sendable {
    public var layoutUpdatedAt: Int64
    public var blockTimestamps: [String: Int64]
    public var tombstones: [String: Int64]
    /// Maps `block.id.uuidString.lowercased()` -> `secondaryComputerKey` (`apiKeyHead`) for cross-computer blocks.
    public var secondaryComputerKeys: [String: String]
    /// Portable workspace snapshot where primary blocks have `computerID == nil` and secondary blocks carry the
    /// deterministic UUID derived from their `secondaryComputerKeys` entry.
    public var workspace: Workspace

    public init(layoutUpdatedAt: Int64,
                blockTimestamps: [String: Int64],
                tombstones: [String: Int64],
                secondaryComputerKeys: [String: String] = [:],
                workspace: Workspace) {
        self.layoutUpdatedAt = layoutUpdatedAt
        self.blockTimestamps = blockTimestamps
        self.tombstones = tombstones
        self.secondaryComputerKeys = secondaryComputerKeys
        self.workspace = workspace
    }
}

public struct CloudWorkspaceBundle: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var updatedAt: Int64
    public var updatedBy: String?
    /// Keyed by each primary computer's immutable `apiKeyHead` (e.g. `sk-abcd1234-qrstuvwx`).
    public var entries: [String: CloudWorkspaceEntry]

    public init(schemaVersion: Int = Self.currentSchemaVersion,
                updatedAt: Int64 = 0,
                updatedBy: String? = nil,
                entries: [String: CloudWorkspaceEntry] = [:]) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
        self.entries = entries
    }
}

/// Pure cross-computer LWW merge and portable computer-key translation for Stage 4b cloud vault sync.
public enum CloudWorkspaceSync {
    public struct MergeResult: Equatable, Sendable {
        public var bundle: CloudWorkspaceBundle
        /// True when `bundle` differs from `local` (remote contributed updates).
        public var changedLocally: Bool
        /// True when `bundle` differs from `remote` (local won edits and should be pushed to the vault).
        public var needsPush: Bool
    }

    /// Deterministic UUID for a stable cross-device computer key (`apiKeyHead`) so secondary blocks stay consistent
    /// across devices even though each device generates its own random `HostProfile.id`.
    public static func portableComputerID(for computerKey: String) -> UUID {
        // Stable FNV-1a 128-bit hash formatted as RFC 4122 v5-like UUID (pure Foundation, zero crypto dependency).
        let input = Array("9vibe-computer-v1:\(computerKey.lowercased())".utf8)
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x84222325cbf29ce4
        for (idx, b) in input.enumerated() {
            h1 ^= UInt64(b)
            h1 &*= 0x100000001b3
            h2 ^= UInt64(b) &+ UInt64(idx &* 31)
            h2 &*= 0x100000001b3
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(16)
        for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8((h1 >> shift) & 0xFF)) }
        for shift in stride(from: 56, through: 0, by: -8) { bytes.append(UInt8((h2 >> shift) & 0xFF)) }
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// Converts a device-local workspace (using local `HostProfile.id`s) into a portable `CloudWorkspaceEntry`
    /// where every secondary block is mapped to its stable `apiKeyHead`.
    public static func exportEntry(
        workspace: Workspace,
        state: WorkspaceSyncState,
        localIDToComputerKey: [UUID: String],
        now: Int64
    ) -> CloudWorkspaceEntry {
        var secondaryMap: [String: String] = [:]
        var portableBlocks: [Block] = []
        for var block in workspace.blocks {
            if let cid = block.computerID {
                guard let key = localIDToComputerKey[cid] else { continue }
                let pid = portableComputerID(for: key)
                block.computerID = pid
                secondaryMap[block.id.uuidString.lowercased()] = key
            }
            portableBlocks.append(block)
        }
        let portableWorkspace = Workspace.rebuilt(
            blocks: portableBlocks,
            mode: workspace.mode,
            tree: workspace.tree,
            windows: workspace.windows,
            maximised: workspace.maximised,
            focused: workspace.focused,
            tiledArrangement: workspace.tiledArrangement,
            tiledSizing: workspace.tiledSizing
        )
        let layoutTs = state.layoutUpdatedAt > 0 ? state.layoutUpdatedAt : now
        var tsMap: [String: Int64] = [:]
        for b in portableWorkspace.blocks {
            tsMap[b.id.uuidString.lowercased()] = state.blockTimestamps[b.id] ?? layoutTs
        }
        var tombMap: [String: Int64] = [:]
        for (id, ts) in state.tombstones where ts > 0 {
            tombMap[id.uuidString.lowercased()] = ts
        }
        return CloudWorkspaceEntry(
            layoutUpdatedAt: layoutTs,
            blockTimestamps: tsMap,
            tombstones: tombMap,
            secondaryComputerKeys: secondaryMap,
            workspace: portableWorkspace
        )
    }

    /// Projects a portable `CloudWorkspaceEntry` back into a device-local `Workspace` using this device's paired
    /// `computerKey -> localUUID` map. Secondary blocks for computers not yet paired on this device are omitted from
    /// the local screen without creating tombstones, so they stay safe in the cloud bundle for other devices.
    public static func importEntry(
        _ entry: CloudWorkspaceEntry,
        computerKeyToLocalID: [String: UUID]
    ) -> (workspace: Workspace, state: WorkspaceSyncState) {
        var localBlocks: [Block] = []
        for var block in entry.workspace.blocks {
            let keyID = block.id.uuidString.lowercased()
            if block.computerID != nil {
                guard let ckey = entry.secondaryComputerKeys[keyID],
                      let localID = computerKeyToLocalID[ckey] else { continue }
                block.computerID = localID
            }
            localBlocks.append(block)
        }
        let localWorkspace = Workspace.rebuilt(
            blocks: localBlocks,
            mode: entry.workspace.mode,
            tree: entry.workspace.tree,
            windows: entry.workspace.windows,
            maximised: entry.workspace.maximised,
            focused: entry.workspace.focused,
            tiledArrangement: entry.workspace.tiledArrangement,
            tiledSizing: entry.workspace.tiledSizing
        )
        let liveIDs = Set(localWorkspace.blocks.map(\.id))
        var blockTs: [UUID: Int64] = [:]
        for (k, v) in entry.blockTimestamps where v > 0 {
            if let id = UUID(uuidString: k), liveIDs.contains(id) { blockTs[id] = v }
        }
        var tombs: [UUID: Int64] = [:]
        for (k, v) in entry.tombstones where v > 0 {
            if let id = UUID(uuidString: k) { tombs[id] = v }
        }
        let state = WorkspaceSyncState(
            revision: 0,
            layoutUpdatedAt: entry.layoutUpdatedAt,
            blockTimestamps: blockTs,
            tombstones: tombs,
            hasLocalEdits: true
        )
        return (localWorkspace, state)
    }

    /// Merges two full multi-computer `CloudWorkspaceBundle`s deterministically using per-block LWW + tombstones.
    public static func merge(local: CloudWorkspaceBundle, remote: CloudWorkspaceBundle, now: Int64) -> MergeResult {
        var allKeys = Set(local.entries.keys)
        allKeys.formUnion(remote.entries.keys)
        var mergedEntries: [String: CloudWorkspaceEntry] = [:]

        for key in allKeys.sorted() {
            switch (local.entries[key], remote.entries[key]) {
            case (let l?, let r?):
                mergedEntries[key] = mergeEntry(local: l, remote: r, now: now)
            case (let l?, nil):
                mergedEntries[key] = l
            case (nil, let r?):
                mergedEntries[key] = r
            case (nil, nil):
                break
            }
        }

        let merged = CloudWorkspaceBundle(
            schemaVersion: CloudWorkspaceBundle.currentSchemaVersion,
            updatedAt: max(local.updatedAt, remote.updatedAt),
            updatedBy: local.updatedAt > remote.updatedAt ? local.updatedBy : remote.updatedBy,
            entries: mergedEntries
        )
        return MergeResult(
            bundle: merged,
            changedLocally: merged.entries != local.entries,
            needsPush: merged.entries != remote.entries
        )
    }

    /// Merges two entries for the same primary computer (including BOTH primary and secondary-computer blocks).
    public static func mergeEntry(local: CloudWorkspaceEntry, remote: CloudWorkspaceEntry, now: Int64) -> CloudWorkspaceEntry {
        let localMap = Dictionary(uniqueKeysWithValues: local.workspace.blocks.map { ($0.id, $0) })
        let remoteMap = Dictionary(uniqueKeysWithValues: remote.workspace.blocks.map { ($0.id, $0) })
        let localTs = parseUUIDMap(local.blockTimestamps)
        let remoteTs = parseUUIDMap(remote.blockTimestamps)
        var localTombs = parseUUIDMap(local.tombstones)
        var remoteTombs = parseUUIDMap(remote.tombstones)
        pruneTombstones(&localTombs, now: now)
        pruneTombstones(&remoteTombs, now: now)

        var ordered: [UUID] = []
        var seen = Set<UUID>()
        for id in remote.workspace.blocks.map(\.id) + local.workspace.blocks.map(\.id)
            + Array(remoteTombs.keys) + Array(localTombs.keys) {
            if seen.insert(id).inserted { ordered.append(id) }
        }

        var surviving: [Block] = []
        var nextTs: [String: Int64] = [:]
        var nextTombs: [UUID: Int64] = [:]
        var nextSecondary: [String: String] = [:]

        for id in ordered {
            let keyStr = id.uuidString.lowercased()
            let lb = localMap[id]
            let rb = remoteMap[id]
            let lEdit: Int64 = lb != nil ? (localTs[id] ?? local.layoutUpdatedAt) : 0
            let rEdit: Int64 = rb != nil ? (remoteTs[id] ?? remote.layoutUpdatedAt) : 0
            let maxDel = max(localTombs[id] ?? 0, remoteTombs[id] ?? 0)
            let maxEdit = max(lEdit, rEdit)

            if maxDel > 0 && maxDel >= maxEdit {
                nextTombs[id] = maxDel
                continue
            }

            let chosen: Block
            let chosenTs: Int64
            let fromLocal: Bool
            if let lb, let rb {
                if lEdit > rEdit {
                    chosen = lb; chosenTs = lEdit; fromLocal = true
                } else {
                    chosen = rb; chosenTs = rEdit; fromLocal = false
                }
            } else if let lb {
                chosen = lb; chosenTs = lEdit; fromLocal = true
            } else if let rb {
                chosen = rb; chosenTs = rEdit; fromLocal = false
            } else {
                continue
            }

            surviving.append(chosen)
            nextTs[keyStr] = chosenTs
            if chosen.computerID != nil {
                if let secKey = (fromLocal ? local.secondaryComputerKeys[keyStr] : remote.secondaryComputerKeys[keyStr])
                    ?? local.secondaryComputerKeys[keyStr] ?? remote.secondaryComputerKeys[keyStr] {
                    nextSecondary[keyStr] = secKey
                }
            }
        }

        pruneTombstones(&nextTombs, now: now)
        let layoutSource = local.layoutUpdatedAt > remote.layoutUpdatedAt ? local.workspace : remote.workspace
        let mergedWorkspace = Workspace.rebuilt(
            blocks: surviving,
            mode: layoutSource.mode,
            tree: layoutSource.tree,
            windows: layoutSource.windows,
            maximised: layoutSource.maximised,
            focused: layoutSource.focused,
            tiledArrangement: layoutSource.tiledArrangement,
            tiledSizing: layoutSource.tiledSizing
        )

        let liveKeys = Set(mergedWorkspace.blocks.map { $0.id.uuidString.lowercased() })
        let cleanTs = nextTs.filter { liveKeys.contains($0.key) }
        let cleanSecondary = nextSecondary.filter { liveKeys.contains($0.key) }
        var tombStrings: [String: Int64] = [:]
        for (id, ts) in nextTombs { tombStrings[id.uuidString.lowercased()] = ts }

        return CloudWorkspaceEntry(
            layoutUpdatedAt: max(local.layoutUpdatedAt, remote.layoutUpdatedAt),
            blockTimestamps: cleanTs,
            tombstones: tombStrings,
            secondaryComputerKeys: cleanSecondary,
            workspace: mergedWorkspace
        )
    }

    private static func parseUUIDMap(_ raw: [String: Int64]) -> [UUID: Int64] {
        var out: [UUID: Int64] = [:]
        for (k, v) in raw where v > 0 {
            if let id = UUID(uuidString: k) { out[id] = max(out[id] ?? 0, v) }
        }
        return out
    }

    private static func pruneTombstones(_ map: inout [UUID: Int64], now: Int64) {
        let cutoff = now > WorkspaceSync.tombstoneTTLMs ? now - WorkspaceSync.tombstoneTTLMs : 0
        map = map.filter { $0.value >= cutoff }
        if map.count > WorkspaceSync.maxTombstones {
            let kept = map.sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key.uuidString < rhs.key.uuidString
            }.prefix(WorkspaceSync.maxTombstones)
            map = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
    }
}
