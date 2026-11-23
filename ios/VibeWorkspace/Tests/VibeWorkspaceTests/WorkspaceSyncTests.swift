import XCTest
@testable import VibeWorkspace

final class WorkspaceSyncTests: XCTestCase {
    func testRecordChangesTracksEditsTombstonesAndLayout() {
        var state = WorkspaceSyncState()
        var w1 = Workspace(mode: .tabs)
        let termID = w1.add(.terminal(sessionID: "s1"))!
        let noteID = w1.add(.note(title: "v1", text: "hello"))!

        WorkspaceSync.recordChanges(from: Workspace(mode: .tabs), to: w1, state: &state, now: 1000)
        XCTAssertEqual(state.blockTimestamps[termID], 1000)
        XCTAssertEqual(state.blockTimestamps[noteID], 1000)
        XCTAssertEqual(state.layoutUpdatedAt, 1000)
        XCTAssertTrue(state.tombstones.isEmpty)

        // Edit note content only -> bumps only note timestamp
        var w2 = w1
        w2.setNote(noteID, title: "v2", text: "updated")
        WorkspaceSync.recordChanges(from: w1, to: w2, state: &state, now: 2000)
        XCTAssertEqual(state.blockTimestamps[noteID], 2000)
        XCTAssertEqual(state.blockTimestamps[termID], 1000)
        XCTAssertEqual(state.layoutUpdatedAt, 1000)

        // Delete note -> records tombstone and removes live timestamp
        var w3 = w2
        w3.remove(noteID)
        WorkspaceSync.recordChanges(from: w2, to: w3, state: &state, now: 3000)
        XCTAssertEqual(state.tombstones[noteID], 3000)
        XCTAssertNil(state.blockTimestamps[noteID])
        XCTAssertEqual(state.layoutUpdatedAt, 3000)
    }

    func testPerBlockLWWMergeCombinesConcurrentDevicesAndPreservesSecondaryComputerBlocks() {
        let secondaryComputer = UUID()

        // Local device has primary terminal, primary note (edited at 2000), and a secondary-computer terminal
        var local = Workspace(mode: .tabs)
        let termID = local.add(.terminal(sessionID: "s1"))!
        let noteID = local.add(.note(title: "Shared", text: "older local"))!
        let localOnlyNoteID = local.add(.note(title: "Local offline", text: "keep me"))!
        let secondaryTermID = local.add(.terminal(sessionID: "linux-1"), on: secondaryComputer)!

        let localState = WorkspaceSyncState(
            revision: 1,
            layoutUpdatedAt: 2000,
            blockTimestamps: [termID: 1000, noteID: 2000, localOnlyNoteID: 2500],
            tombstones: [:]
        )

        // Remote device (e.g. iPad) edited Shared note LATER (3000), switched to tiled mode (3000), and added a Port page (2800)
        var remote = Workspace(mode: .tiled)
        remote.add(.terminal(sessionID: "s1"), id: termID)
        remote.add(.note(title: "Shared", text: "newer from iPad"), id: noteID)
        let remotePortID = remote.add(.port(number: 5173, path: "/dash"))!

        let remoteDoc = WorkspaceSyncDocument(
            revision: 2,
            updatedBy: "ipad-b",
            layoutUpdatedAt: 3000,
            blockTimestamps: [
                termID.uuidString.lowercased(): 1000,
                noteID.uuidString.lowercased(): 3000,
                remotePortID.uuidString.lowercased(): 2800,
            ],
            tombstones: [:],
            workspace: remote
        )

        let merged = WorkspaceSync.merge(localWorkspace: local, localState: localState, remoteDoc: remoteDoc, now: 3500)
        XCTAssertTrue(merged.changedLocally)
        XCTAssertTrue(merged.needsPush, "local-only offline note won and should be pushed back to host")
        XCTAssertEqual(merged.state.revision, 2)
        XCTAssertEqual(merged.workspace.mode, .tiled, "newer remote layout mode wins")
        XCTAssertEqual(merged.workspace.block(noteID)?.kind, .note(title: "Shared", text: "newer from iPad"))
        XCTAssertEqual(merged.workspace.block(localOnlyNoteID)?.kind, .note(title: "Local offline", text: "keep me"))
        XCTAssertEqual(merged.workspace.block(remotePortID)?.kind, .port(number: 5173, path: "/dash"))
        // Secondary-computer block stays intact locally!
        XCTAssertEqual(merged.workspace.block(secondaryTermID)?.computerID, secondaryComputer)
        XCTAssertEqual(merged.workspace.block(secondaryTermID)?.kind, .terminal(sessionID: "linux-1"))

        // Extracted primary doc must NEVER leak secondary-computer blocks to the host
        let extracted = WorkspaceSync.extractPrimaryDocument(workspace: merged.workspace, state: merged.state, now: 3500)
        XCTAssertNil(extracted.workspace.block(secondaryTermID))
        XCTAssertEqual(extracted.workspace.blocks.count, 4)
    }

    func testRemoteTombstoneDeletesOlderLocalBlockAndConvergesWithoutPush() {
        var local = Workspace(mode: .tabs)
        let termID = local.add(.terminal(sessionID: "s1"))!
        let noteID = local.add(.note(title: "Old", text: "stale"))!
        let localState = WorkspaceSyncState(
            revision: 1,
            layoutUpdatedAt: 1000,
            blockTimestamps: [termID: 1000, noteID: 1200],
            tombstones: [:]
        )

        var remote = Workspace(mode: .tabs)
        remote.add(.terminal(sessionID: "s1"), id: termID)
        let remoteDoc = WorkspaceSyncDocument(
            revision: 2,
            updatedBy: "ipad-b",
            layoutUpdatedAt: 2000,
            blockTimestamps: [termID.uuidString.lowercased(): 1000],
            tombstones: [noteID.uuidString.lowercased(): 2000],
            workspace: remote
        )

        let merged = WorkspaceSync.merge(localWorkspace: local, localState: localState, remoteDoc: remoteDoc, now: 2500)
        XCTAssertTrue(merged.changedLocally)
        XCTAssertFalse(merged.needsPush, "remote already holds the canonical merged state")
        XCTAssertNil(merged.workspace.block(noteID))
        XCTAssertEqual(merged.state.tombstones[noteID], 2000)
    }

    func testPristineDeviceAdoptsRemoteWorkspaceWithoutDuplicatePlaceholderOrStaleFocus() {
        // Fresh device with auto-bound firstLayout placeholder (revision 0, hasLocalEdits = false)
        var pristineLocal = Workspace(mode: .tabs)
        let placeholderID = pristineLocal.add(.terminal(sessionID: "s1"))!
        let pristineState = WorkspaceSyncState(revision: 0, layoutUpdatedAt: 9999, blockTimestamps: [placeholderID: 9999], tombstones: [:], hasLocalEdits: false)

        // Host already has Device 1's workspace focused on a Note (layoutUpdatedAt 1000 < 9999)
        var remote = Workspace(mode: .tabs)
        let termID = remote.add(.terminal(sessionID: "s1"))!
        let noteID = remote.add(.note(title: "Synced Ops", text: "From Device 1"))!
        let remoteDoc = WorkspaceSyncDocument(
            revision: 3,
            updatedBy: "iphone-1",
            layoutUpdatedAt: 1000,
            blockTimestamps: [termID.uuidString.lowercased(): 1000, noteID.uuidString.lowercased(): 1000],
            tombstones: [:],
            workspace: remote
        )

        let merged = WorkspaceSync.merge(localWorkspace: pristineLocal, localState: pristineState, remoteDoc: remoteDoc, now: 10_000)
        XCTAssertTrue(merged.changedLocally)
        XCTAssertFalse(merged.needsPush)
        XCTAssertEqual(merged.workspace.blocks.count, 2, "no ghost placeholder terminal left behind")
        XCTAssertEqual(merged.workspace.focused, noteID, "adopts remote active tab")
        XCTAssertEqual(merged.workspace.block(noteID)?.kind, .note(title: "Synced Ops", text: "From Device 1"))
        XCTAssertEqual(merged.state.revision, 3)
    }
}
