import Foundation
import XCTest
@testable import VibeWorkspace

final class CloudWorkspaceSyncTests: XCTestCase {
    func testCrossComputerBlocksTranslateBetweenDifferentDeviceLocalProfileUUIDs() throws {
        let macKey = "sk-mac11111-aaaaaaaa"
        let linuxKey = "sk-lnx22222-bbbbbbbb"
        let deviceALinuxUUID = UUID()
        let deviceBLinuxUUID = UUID()

        // Device A builds a multi-computer workspace (primary Mac + secondary Linux + Note).
        var wsA = Workspace(mode: .tiled)
        let macTerm = wsA.add(.terminal(sessionID: "s1"))!
        let linuxTerm = wsA.add(.terminal(sessionID: "lnx-1"), on: deviceALinuxUUID)!
        let note = wsA.add(.note(title: "Deploy", text: "From Device A"))!
        wsA.arrange(.mainAndStack)

        let stateA = WorkspaceSyncState(
            revision: 1,
            layoutUpdatedAt: 1000,
            blockTimestamps: [macTerm: 1000, linuxTerm: 1000, note: 1000],
            tombstones: [:],
            hasLocalEdits: true
        )
        let entry = CloudWorkspaceSync.exportEntry(
            workspace: wsA,
            state: stateA,
            localIDToComputerKey: [deviceALinuxUUID: linuxKey],
            now: 1000
        )

        // Portable entry uses deterministic secondary computer ID, never Device A's local UUID.
        XCTAssertNotEqual(entry.workspace.block(linuxTerm)?.computerID, deviceALinuxUUID)
        XCTAssertEqual(entry.secondaryComputerKeys[linuxTerm.uuidString.lowercased()], linuxKey)

        // Round-trip through JSON (as encrypted inside the vault).
        let bundle = CloudWorkspaceBundle(updatedAt: 1000, updatedBy: "ios-a", entries: [macKey: entry])
        let decoded = try JSONDecoder().decode(CloudWorkspaceBundle.self, from: JSONEncoder().encode(bundle))
        XCTAssertEqual(decoded, bundle)

        // Device B imports using its OWN local UUID for Linux -> secondary block maps seamlessly!
        let importedB = CloudWorkspaceSync.importEntry(
            decoded.entries[macKey]!,
            computerKeyToLocalID: [linuxKey: deviceBLinuxUUID]
        )
        XCTAssertEqual(importedB.workspace.blocks.count, 3)
        XCTAssertEqual(importedB.workspace.block(linuxTerm)?.computerID, deviceBLinuxUUID)
        XCTAssertEqual(importedB.workspace.block(note)?.kind, .note(title: "Deploy", text: "From Device A"))
        XCTAssertEqual(importedB.workspace.activeTiledArrangement, .mainAndStack)

        // Device C has NOT paired with Linux yet -> safely shows Mac + Note without crashing or losing the cloud block!
        let importedC = CloudWorkspaceSync.importEntry(decoded.entries[macKey]!, computerKeyToLocalID: [:])
        XCTAssertEqual(importedC.workspace.blocks.count, 2)
        XCTAssertNil(importedC.workspace.block(linuxTerm))
        XCTAssertEqual(importedC.workspace.block(note)?.kind, .note(title: "Deploy", text: "From Device A"))
    }

    func testCloudBundleMergeCombinesConcurrentMultiComputerEditsAndPreservesOtherComputers() {
        let macKey = "sk-mac11111-aaaaaaaa"
        let studioKey = "sk-stu33333-cccccccc"
        let linuxKey = "sk-lnx22222-bbbbbbbb"
        let localLinux = UUID()

        var baseWS = Workspace(mode: .tabs)
        let term = baseWS.add(.terminal(sessionID: "s1"))!
        let note = baseWS.add(.note(title: "Plan", text: "v1"))!

        // Device A edits the note at t=2000 and adds a secondary Linux terminal.
        var wsA = baseWS
        wsA.setNote(note, title: "Plan", text: "v2 from A")
        let lnxBlock = wsA.add(.terminal(sessionID: "l1"), on: localLinux)!
        let entryA = CloudWorkspaceSync.exportEntry(
            workspace: wsA,
            state: WorkspaceSyncState(layoutUpdatedAt: 2000, blockTimestamps: [term: 1000, note: 2000, lnxBlock: 2000], hasLocalEdits: true),
            localIDToComputerKey: [localLinux: linuxKey],
            now: 2000
        )

        // Device B concurrently adds a Files block at t=1500 and also has a workspace for Studio.
        var wsB = baseWS
        let files = wsB.add(.files(path: "/tmp"))!
        let entryB = CloudWorkspaceSync.exportEntry(
            workspace: wsB,
            state: WorkspaceSyncState(layoutUpdatedAt: 1500, blockTimestamps: [term: 1000, note: 1000, files: 1500], hasLocalEdits: true),
            localIDToComputerKey: [:],
            now: 1500
        )
        var studioWS = Workspace(mode: .windows)
        let studioNote = studioWS.add(.note(title: "Studio", text: "Offline note"))!
        let studioEntry = CloudWorkspaceSync.exportEntry(
            workspace: studioWS,
            state: WorkspaceSyncState(layoutUpdatedAt: 1800, blockTimestamps: [studioNote: 1800], hasLocalEdits: true),
            localIDToComputerKey: [:],
            now: 1800
        )

        let bundleA = CloudWorkspaceBundle(updatedAt: 2000, updatedBy: "ios-a", entries: [macKey: entryA])
        let bundleB = CloudWorkspaceBundle(updatedAt: 1800, updatedBy: "ios-b", entries: [macKey: entryB, studioKey: studioEntry])

        let merged = CloudWorkspaceSync.merge(local: bundleA, remote: bundleB, now: 2100)
        XCTAssertTrue(merged.changedLocally, "picked up Files block and Studio workspace from B")
        XCTAssertTrue(merged.needsPush, "A's newer note and Linux block must push back")

        let macMerged = merged.bundle.entries[macKey]!
        XCTAssertEqual(macMerged.workspace.blocks.count, 4, "term + note + lnxBlock + files")
        XCTAssertEqual(macMerged.workspace.block(note)?.kind, .note(title: "Plan", text: "v2 from A"))
        XCTAssertNotNil(macMerged.workspace.block(files))
        XCTAssertEqual(macMerged.secondaryComputerKeys[lnxBlock.uuidString.lowercased()], linuxKey)
        XCTAssertEqual(merged.bundle.entries[studioKey]?.workspace.block(studioNote)?.kind, .note(title: "Studio", text: "Offline note"))
    }

    func testCloudBundleMergesComputersRenamesTombstonesAndRedactsSecrets() throws {
        let macKey = "sk-mac11111-aaaaaaaa"
        let oldBoxKey = "sk-old99999-zzzzzzzz"

        let localMac = CloudComputerRecord(
            apiKeyHead: macKey, name: "Mac Old", nameUpdatedAt: 1000,
            serverURL: "https://relay.example", hostX25519: "xpub", hostEd25519: "edpub",
            backendURL: "https://9vibe.cc", apiKeyTail: "tail1234", updatedAt: 1000
        )
        let remoteMac = CloudComputerRecord(
            apiKeyHead: macKey, name: "Mac Studio Pro", nameUpdatedAt: 2500,
            serverURL: "https://relay.example", hostX25519: "xpub", hostEd25519: "edpub",
            backendURL: "https://9vibe.cc", apiKeyTail: nil, updatedAt: 1500
        )
        let deletedBox = CloudComputerRecord(
            apiKeyHead: oldBoxKey, name: "Old Box", nameUpdatedAt: 900,
            serverURL: "http://10.0.0.9:2308", apiKeyTail: "oldtail1", updatedAt: 900
        )

        let local = CloudWorkspaceBundle(
            updatedAt: 1000,
            computers: [macKey: localMac, oldBoxKey: deletedBox]
        )
        let remote = CloudWorkspaceBundle(
            updatedAt: 2500,
            computers: [macKey: remoteMac],
            computerTombstones: [oldBoxKey: 2000]
        )

        let merged = CloudWorkspaceSync.merge(local: local, remote: remote, now: 3000)
        XCTAssertTrue(merged.changedLocally)
        XCTAssertEqual(merged.bundle.computers[macKey]?.name, "Mac Studio Pro", "newer remote rename wins")
        XCTAssertEqual(merged.bundle.computers[macKey]?.nameUpdatedAt, 2500)
        XCTAssertEqual(merged.bundle.computers[macKey]?.apiKeyTail, "tail1234", "non-nil tail preserved across merge")
        XCTAssertNil(merged.bundle.computers[oldBoxKey], "tombstone removes older deleted computer")
        XCTAssertEqual(merged.bundle.computerTombstones[oldBoxKey], 2000)

        // Redacting secrets strips every apiKeyTail before local disk caching.
        let redacted = merged.bundle.redactingSecrets()
        XCTAssertNil(redacted.computers[macKey]?.apiKeyTail)
        XCTAssertEqual(redacted.computers[macKey]?.name, "Mac Studio Pro")

        // Backward compatibility: v1 JSON without `computers` / `computerTombstones` decodes cleanly.
        let v1JSON = Data(#"{"schemaVersion":1,"updatedAt":500,"entries":{}}"#.utf8)
        let decodedV1 = try JSONDecoder().decode(CloudWorkspaceBundle.self, from: v1JSON)
        XCTAssertTrue(decodedV1.computers.isEmpty)
        XCTAssertTrue(decodedV1.computerTombstones.isEmpty)
    }
}
