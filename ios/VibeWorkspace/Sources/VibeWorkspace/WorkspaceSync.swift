import Foundation

/// Persistent per-computer sync metadata kept alongside the local workspace JSON file.
/// Tracks the last confirmed host revision, layout edit time, per-block timestamps, and deletion tombstones
/// so two devices editing offline or concurrently merge deterministically without losing blocks or notes.
public struct WorkspaceSyncState: Codable, Equatable, Sendable {
    public var revision: Int
    public var layoutUpdatedAt: Int64
    public var blockTimestamps: [UUID: Int64]
    public var tombstones: [UUID: Int64]
    /// True once the user has explicitly modified this workspace locally (false on a pristine `firstLayout` bootstrap
    /// so a fresh device adopts the host's synced layout instead of overriding it with an auto-bound placeholder).
    public var hasLocalEdits: Bool

    public init(revision: Int = 0, layoutUpdatedAt: Int64 = 0,
                blockTimestamps: [UUID: Int64] = [:], tombstones: [UUID: Int64] = [:],
                hasLocalEdits: Bool = false) {
        self.revision = revision
        self.layoutUpdatedAt = layoutUpdatedAt
        self.blockTimestamps = blockTimestamps
        self.tombstones = tombstones
        self.hasLocalEdits = hasLocalEdits
    }

    private enum Keys: String, CodingKey {
        case revision, layoutUpdatedAt, blockTimestamps, tombstones, hasLocalEdits
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        layoutUpdatedAt = try c.decodeIfPresent(Int64.self, forKey: .layoutUpdatedAt) ?? 0
        blockTimestamps = try c.decodeIfPresent([UUID: Int64].self, forKey: .blockTimestamps) ?? [:]
        tombstones = try c.decodeIfPresent([UUID: Int64].self, forKey: .tombstones) ?? [:]
        hasLocalEdits = try c.decodeIfPresent(Bool.self, forKey: .hasLocalEdits) ?? (revision > 0 || layoutUpdatedAt > 0)
    }
}

/// Wire document exchanged with the host (`workspace:get`, `workspace:set`, `workspace:updated`).
/// Contains ONLY blocks belonging to this host (`computerID == nil`); secondary-computer blocks stay local on each client.
public struct WorkspaceSyncDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var revision: Int
    public var updatedBy: String?
    public var layoutUpdatedAt: Int64
    public var blockTimestamps: [String: Int64]
    public var tombstones: [String: Int64]
    public var workspace: Workspace

    public init(schemaVersion: Int = Self.currentSchemaVersion, revision: Int = 0, updatedBy: String? = nil,
                layoutUpdatedAt: Int64, blockTimestamps: [String: Int64], tombstones: [String: Int64],
                workspace: Workspace) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.updatedBy = updatedBy
        self.layoutUpdatedAt = layoutUpdatedAt
        self.blockTimestamps = blockTimestamps
        self.tombstones = tombstones
        self.workspace = workspace
    }
}

/// Pure per-block Last-Writer-Wins (LWW) workspace sync engine shared by the iOS app and tested independently.
public enum WorkspaceSync {
    public static let maxTombstones = 200
    public static let tombstoneTTLMs: Int64 = 30 * 24 * 60 * 60 * 1000

    public struct MergeResult: Equatable, Sendable {
        public var workspace: Workspace
        public var state: WorkspaceSyncState
        /// True when the local workspace changed as a result of merging the remote document.
        public var changedLocally: Bool
        /// True when local edits/blocks won over the remote document and should be pushed back to the host.
        public var needsPush: Bool
    }

    /// Updates `state` timestamps and tombstones by diffing primary-computer blocks (`computerID == nil`)
    /// and layout properties between `old` and `new`.
    public static func recordChanges(from old: Workspace, to new: Workspace,
                                     state: inout WorkspaceSyncState, now: Int64) {
        let oldPrimary = Dictionary(uniqueKeysWithValues: old.blocks.filter { $0.computerID == nil }.map { ($0.id, $0) })
        let newPrimary = Dictionary(uniqueKeysWithValues: new.blocks.filter { $0.computerID == nil }.map { ($0.id, $0) })
        var structuralChange = false

        for (id, block) in newPrimary {
            if let prev = oldPrimary[id] {
                if prev.kind != block.kind {
                    state.blockTimestamps[id] = max(state.blockTimestamps[id] ?? 0, now)
                    state.tombstones.removeValue(forKey: id)
                }
            } else {
                state.blockTimestamps[id] = max(state.blockTimestamps[id] ?? 0, now)
                state.tombstones.removeValue(forKey: id)
                structuralChange = true
            }
        }

        for id in oldPrimary.keys where newPrimary[id] == nil {
            state.tombstones[id] = max(state.tombstones[id] ?? 0, now)
            state.blockTimestamps.removeValue(forKey: id)
            structuralChange = true
        }

        if structuralChange
            || old.mode != new.mode
            || old.tree != new.tree
            || old.tiledArrangement != new.tiledArrangement
            || old.tiledSizing != new.tiledSizing
            || old.windows != new.windows
            || old.maximised != new.maximised
            || old.focused != new.focused {
            state.layoutUpdatedAt = max(state.layoutUpdatedAt, now)
        }
        pruneTombstones(&state.tombstones, now: now)
    }

    /// Builds a clean primary-only sync document ready to send to the primary computer's host.
    public static func extractPrimaryDocument(workspace: Workspace, state: WorkspaceSyncState,
                                              deviceId: String? = nil, now: Int64) -> WorkspaceSyncDocument {
        var primary = workspace
        for b in workspace.blocks where b.computerID != nil {
            primary.remove(b.id)
        }
        let layoutTs = state.layoutUpdatedAt > 0 ? state.layoutUpdatedAt : now
        var tsMap: [String: Int64] = [:]
        for b in primary.blocks {
            tsMap[b.id.uuidString.lowercased()] = state.blockTimestamps[b.id] ?? layoutTs
        }
        var prunedTombstones = state.tombstones
        pruneTombstones(&prunedTombstones, now: now)
        var tombMap: [String: Int64] = [:]
        for (id, ts) in prunedTombstones {
            tombMap[id.uuidString.lowercased()] = ts
        }
        return WorkspaceSyncDocument(
            schemaVersion: WorkspaceSyncDocument.currentSchemaVersion,
            revision: state.revision,
            updatedBy: deviceId,
            layoutUpdatedAt: layoutTs,
            blockTimestamps: tsMap,
            tombstones: tombMap,
            workspace: primary
        )
    }

    /// Merges a remote host document into the local workspace using per-block LWW + deletion tombstones.
    /// Secondary-computer blocks (`computerID != nil`) are preserved locally untouched.
    public static func merge(localWorkspace: Workspace, localState: WorkspaceSyncState,
                             remoteDoc: WorkspaceSyncDocument, now: Int64) -> MergeResult {
        let localPrimaryBlocks = localWorkspace.blocks.filter { $0.computerID == nil }
        let localSecondaryBlocks = localWorkspace.blocks.filter { $0.computerID != nil }
        let remotePrimaryBlocks = remoteDoc.workspace.blocks.filter { $0.computerID == nil }

        let remoteBlockTs = parseUUIDMap(remoteDoc.blockTimestamps)
        var remoteTombstones = parseUUIDMap(remoteDoc.tombstones)
        pruneTombstones(&remoteTombstones, now: now)

        // Pristine device joining an existing synced host for the first time: adopt the host's canonical
        // workspace cleanly instead of letting an auto-bound `firstLayout` placeholder clobber focus/tabs.
        if localState.revision == 0 && !localState.hasLocalEdits && !remotePrimaryBlocks.isEmpty {
            let secondaryWindows = localSecondaryBlocks.compactMap { localWorkspace.window($0.id) }
            let adopted = Workspace.rebuilt(
                blocks: remotePrimaryBlocks + localSecondaryBlocks,
                mode: remoteDoc.workspace.mode,
                tree: remoteDoc.workspace.tree,
                windows: remoteDoc.workspace.windows + secondaryWindows,
                maximised: remoteDoc.workspace.maximised,
                focused: remoteDoc.workspace.focused,
                tiledArrangement: remoteDoc.workspace.tiledArrangement,
                tiledSizing: remoteDoc.workspace.tiledSizing
            )
            let livePrimaryIDs = Set(adopted.blocks.filter { $0.computerID == nil }.map(\.id))
            var adoptedTs = remoteBlockTs.filter { livePrimaryIDs.contains($0.key) }
            for id in livePrimaryIDs where adoptedTs[id] == nil {
                adoptedTs[id] = remoteDoc.layoutUpdatedAt
            }
            let nextState = WorkspaceSyncState(
                revision: remoteDoc.revision,
                layoutUpdatedAt: remoteDoc.layoutUpdatedAt,
                blockTimestamps: adoptedTs,
                tombstones: remoteTombstones,
                hasLocalEdits: false
            )
            return MergeResult(
                workspace: adopted,
                state: nextState,
                changedLocally: adopted != localWorkspace,
                needsPush: false
            )
        }

        let localMap = Dictionary(uniqueKeysWithValues: localPrimaryBlocks.map { ($0.id, $0) })
        let remoteMap = Dictionary(uniqueKeysWithValues: remotePrimaryBlocks.map { ($0.id, $0) })

        var orderedIDs: [UUID] = []
        var seen = Set<UUID>()
        for id in remotePrimaryBlocks.map(\.id) + localPrimaryBlocks.map(\.id)
            + Array(remoteTombstones.keys) + Array(localState.tombstones.keys) {
            if seen.insert(id).inserted { orderedIDs.append(id) }
        }

        var survivingPrimary: [Block] = []
        var nextBlockTs: [UUID: Int64] = [:]
        var nextTombstones: [UUID: Int64] = [:]

        for id in orderedIDs {
            let localBlock = localMap[id]
            let remoteBlock = remoteMap[id]
            let localEditTs: Int64 = localBlock != nil ? (localState.blockTimestamps[id] ?? localState.layoutUpdatedAt) : 0
            let remoteEditTs: Int64 = remoteBlock != nil ? (remoteBlockTs[id] ?? remoteDoc.layoutUpdatedAt) : 0
            let localDelTs = localState.tombstones[id] ?? 0
            let remoteDelTs = remoteTombstones[id] ?? 0

            let maxDelTs = max(localDelTs, remoteDelTs)
            let maxEditTs = max(localEditTs, remoteEditTs)

            if maxDelTs > 0 && maxDelTs >= maxEditTs {
                nextTombstones[id] = maxDelTs
                continue
            }

            if let localBlock, let remoteBlock {
                // Strictly newer local edit beats remote; ties converge to remote's canonical version.
                if localEditTs > remoteEditTs {
                    survivingPrimary.append(localBlock)
                    nextBlockTs[id] = localEditTs
                } else {
                    survivingPrimary.append(remoteBlock)
                    nextBlockTs[id] = remoteEditTs
                }
            } else if let localBlock {
                survivingPrimary.append(localBlock)
                nextBlockTs[id] = localEditTs
            } else if let remoteBlock {
                survivingPrimary.append(remoteBlock)
                nextBlockTs[id] = remoteEditTs
            }
        }

        pruneTombstones(&nextTombstones, now: now)

        let localLayoutNewer = localState.layoutUpdatedAt > remoteDoc.layoutUpdatedAt
        let layoutSource = localLayoutNewer ? localWorkspace : remoteDoc.workspace
        // Preserve local structured arrangement & divider sizing if an older host stripped those optional fields
        // while keeping the exact same split tree.
        let preserveLegacyLocalTiled = !localLayoutNewer
            && remoteDoc.workspace.tiledArrangement == nil
            && remoteDoc.workspace.tiledSizing.isDefault
            && remoteDoc.workspace.tree == localWorkspace.tree
        let resolvedArrangement = preserveLegacyLocalTiled ? localWorkspace.tiledArrangement : layoutSource.tiledArrangement
        let resolvedSizing = preserveLegacyLocalTiled ? localWorkspace.tiledSizing : layoutSource.tiledSizing

        // Re-attach local secondary-computer blocks so Stage 2 multi-computer layouts remain intact.
        let secondaryWindows = localSecondaryBlocks.compactMap { localWorkspace.window($0.id) }
        let merged = Workspace.rebuilt(
            blocks: survivingPrimary + localSecondaryBlocks,
            mode: layoutSource.mode,
            tree: layoutSource.tree,
            windows: layoutSource.windows + secondaryWindows,
            maximised: layoutSource.maximised,
            focused: layoutSource.focused,
            tiledArrangement: resolvedArrangement,
            tiledSizing: resolvedSizing
        )

        let livePrimaryIDs = Set(merged.blocks.filter { $0.computerID == nil }.map(\.id))
        let cleanBlockTs = nextBlockTs.filter { livePrimaryIDs.contains($0.key) }

        let nextState = WorkspaceSyncState(
            revision: max(localState.revision, remoteDoc.revision),
            layoutUpdatedAt: max(localState.layoutUpdatedAt, remoteDoc.layoutUpdatedAt),
            blockTimestamps: cleanBlockTs,
            tombstones: nextTombstones,
            hasLocalEdits: localState.hasLocalEdits
        )

        // Compare merged primary view against remote to know if local won anything that host needs to hear about.
        let mergedPrimaryDoc = extractPrimaryDocument(workspace: merged, state: nextState, now: now)
        let remoteNormalized = Workspace.rebuilt(
            blocks: remotePrimaryBlocks,
            mode: remoteDoc.workspace.mode,
            tree: remoteDoc.workspace.tree,
            windows: remoteDoc.workspace.windows,
            maximised: remoteDoc.workspace.maximised,
            focused: remoteDoc.workspace.focused,
            tiledArrangement: remoteDoc.workspace.tiledArrangement,
            tiledSizing: remoteDoc.workspace.tiledSizing
        )
        let needsPush = mergedPrimaryDoc.workspace != remoteNormalized || nextTombstones != remoteTombstones

        return MergeResult(
            workspace: merged,
            state: nextState,
            changedLocally: merged != localWorkspace,
            needsPush: needsPush
        )
    }

    private static func parseUUIDMap(_ raw: [String: Int64]) -> [UUID: Int64] {
        var out: [UUID: Int64] = [:]
        for (k, v) in raw where v > 0 {
            if let id = UUID(uuidString: k) {
                out[id] = max(out[id] ?? 0, v)
            }
        }
        return out
    }

    private static func pruneTombstones(_ map: inout [UUID: Int64], now: Int64) {
        let cutoff = now > tombstoneTTLMs ? now - tombstoneTTLMs : 0
        map = map.filter { $0.value >= cutoff }
        if map.count > maxTombstones {
            let kept = map.sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key.uuidString < rhs.key.uuidString
            }.prefix(maxTombstones)
            map = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
    }
}

extension Workspace {
    /// Internal constructor used by `WorkspaceSync.merge` to rebuild a repaired workspace from merged blocks & layout.
    static func rebuilt(blocks: [Block], mode: Mode, tree: SplitNode?,
                        windows: [Window], maximised: UUID?, focused: UUID?,
                        tiledArrangement: Arrangement? = nil, tiledSizing: TiledSizing = TiledSizing()) -> Workspace {
        var w = Workspace(mode: mode)
        w.replaceContents(blocks: blocks, tree: tree, windows: windows, maximised: maximised, focused: focused,
                          tiledArrangement: tiledArrangement, tiledSizing: tiledSizing)
        return w
    }
}
