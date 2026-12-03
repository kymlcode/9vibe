import XCTest
@testable import VibeTransport
import VibeTransportTesting
import VibeProtocol

@MainActor
final class Stage6TransportTests: XCTestCase {
    private func makeAdmittedConnection(wire: FakeWire) async throws -> HostConnection {
        let conn = HostConnection(
            endpoint: HostEndpoint(url: URL(string: "http://127.0.0.1:2308")!),
            identity: DeviceIdentity(deviceId: "ios-test-s6"),
            credentials: Credentials(apiKeyHead: "sk-abcd1234-qrstuvwx", tail: "mnpqrstu"),
            wire: wire
        )
        try await conn.open(timeout: 2)
        return conn
    }

    func testRemoteDesktopPreservesPreferredMonitorAndSendsTrackpadScroll() async throws {
        let wire = FakeWire.admitting()
        let conn = try await makeAdmittedConnection(wire: wire)
        let desktop = RemoteDesktopSession(connection: { conn })
        desktop.preferredMonitorIndex = 1

        try desktop.start(viewerWidth: 390, dpr: 3, quality: .auto, fastStart: true)
        let dimReq = wire.emitted("get-screen-dimensions").first?.first as? [String: Any]
        let streamReq = wire.emitted("start-streaming").first?.first as? [String: Any]
        XCTAssertEqual(dimReq?["monitorIndex"] as? Int, 1)
        XCTAssertEqual(streamReq?["monitorIndex"] as? Int, 1)

        // Simulate host sending dimensions + 1 valid tile so session transitions to .streaming.
        wire.deliver("screen-dimensions", [["width": 2560, "height": 1440, "tileWidth": 128, "tileHeight": 128, "tileCount": 1, "scaleFactor": 1.0, "originalWidth": 2560, "originalHeight": 1440]])
        var frame = Data()
        var count: UInt32 = 1
        frame.append(Data(bytes: &count, count: 4))
        var ts = Double(1000.0).bitPattern.bigEndian
        frame.append(Data(bytes: &ts, count: 8))
        var header = Data(count: 28)
        header.withUnsafeMutableBytes { ptr in
            ptr.storeBytes(of: UInt32(0).littleEndian, toByteOffset: 0, as: UInt32.self)
            ptr.storeBytes(of: UInt32(0).littleEndian, toByteOffset: 4, as: UInt32.self)
            ptr.storeBytes(of: UInt32(0).littleEndian, toByteOffset: 8, as: UInt32.self)
            ptr.storeBytes(of: UInt32(128).littleEndian, toByteOffset: 12, as: UInt32.self)
            ptr.storeBytes(of: UInt32(128).littleEndian, toByteOffset: 16, as: UInt32.self)
            ptr.storeBytes(of: UInt32(4).littleEndian, toByteOffset: 20, as: UInt32.self)
            ptr.storeBytes(of: UInt32(1).littleEndian, toByteOffset: 24, as: UInt32.self)
        }
        frame.append(header)
        frame.append(Data([0xFF, 0xD8, 0xFF, 0xD9]))
        wire.deliver("tiles-bin-v2", [frame])
        XCTAssertEqual(desktop.state, .streaming)

        // Trackpad scroll emits 2D deltaX/deltaY + continuous + phase + momentumPhase + legacy direction/amount.
        try desktop.scrollTrackpad(deltaX: 8, deltaY: -72, phase: .changed, momentumPhase: .none)
        let scrollEv = wire.emitted("scroll").last?.first as? [String: Any]
        XCTAssertEqual(scrollEv?["deltaX"] as? Int, 8)
        XCTAssertEqual(scrollEv?["deltaY"] as? Int, -72)
        XCTAssertEqual(scrollEv?["continuous"] as? Bool, true)
        XCTAssertEqual(scrollEv?["phase"] as? String, "changed")
        XCTAssertEqual(scrollEv?["momentumPhase"] as? String, "none")
        XCTAssertEqual(scrollEv?["direction"] as? String, "down")
        XCTAssertEqual(scrollEv?["amount"] as? Int, 72)

        // If an older host reports activeIndex 0 when preferredMonitorIndex is 1 (and 1 exists), client reconciles with select_monitor.
        let beforeSelect = wire.emitted("select_monitor").count
        wire.deliver("monitors", [[
            "list": [
                ["index": 0, "name": "Built-in Retina Display", "width": 1440, "height": 900, "x": 0, "y": 0, "scale": 2, "primary": true],
                ["index": 1, "name": "MSI MPG27CQ", "width": 2560, "height": 1440, "x": 1440, "y": 0, "scale": 1, "primary": false],
            ],
            "activeIndex": 0,
        ]])
        XCTAssertEqual(wire.emitted("select_monitor").count, beforeSelect + 1)
        let selectEv = wire.emitted("select_monitor").last?.first as? [String: Any]
        XCTAssertEqual(selectEv?["index"] as? Int, 1)

        // If monitor #1 is physically unplugged, preferredMonitorIndex falls back cleanly to activeIndex 0.
        wire.deliver("monitors", [[
            "list": [
                ["index": 0, "name": "Built-in Retina Display", "width": 1440, "height": 900, "x": 0, "y": 0, "scale": 2, "primary": true],
            ],
            "activeIndex": 0,
        ]])
        XCTAssertEqual(desktop.preferredMonitorIndex, 0)
        desktop.stop()
        conn.close()
    }

    func testRemoteFilesProjectSearchAndRemoteGitRoundTrips() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, items in
            let dict = items.first as? [String: Any] ?? [:]
            switch event {
            case "searchFiles":
                return [["success": true, "files": [
                    ["name": "App.swift", "path": "/repo/Sources/App.swift", "type": "file", "size": 420],
                ]]]
            case "searchInFiles":
                return [["success": true, "results": [
                    ["path": "/repo/Sources/App.swift", "matches": [
                        ["line": 12, "column": 5, "lineText": "let token = 42", "matchLength": 5],
                    ]],
                ]]]
            case "gitBranch":
                return [["success": true, "branch": "main", "ahead": 2, "behind": 1]]
            case "gitStatus":
                return [["success": true, "files": [
                    ["status": "M", "path": "Sources/App.swift", "added": 5, "deleted": 2],
                ]]]
            case "gitDiff":
                return [["success": true, "diff": "@@ -1,2 +1,2 @@\n-old\n+new"]]
            case "gitCommit":
                XCTAssertEqual(dict["message"] as? String, "feat: stage 6")
                return [["success": true, "output": "[main abc1234] feat: stage 6"]]
            case "gitLog":
                return [["success": true, "commits": [["hash": "abc1234", "message": "feat: stage 6"]]]]
            case "gitBranchList":
                return [["success": true, "branches": [["name": "main", "current": true, "remote": false]]]]
            default:
                return [["success": true]]
            }
        }
        let conn = try await makeAdmittedConnection(wire: wire)

        let files = RemoteFiles(connection: { conn })
        let shortHits = try await files.searchFiles(workspace: "/repo", query: "a")
        XCTAssertTrue(shortHits.isEmpty, "queries under 2 chars return empty without requesting")
        let hits = try await files.searchFiles(workspace: "/repo", query: "App")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].relativePath, "Sources/App.swift")

        let code = try await files.searchInFiles(workspace: "/repo", query: "token", caseSensitive: true)
        XCTAssertEqual(code.count, 1)
        XCTAssertEqual(code[0].matches.first?.line, 12)

        let git = RemoteGit(connection: { conn })
        let branch = try await git.branch(repoPath: "/repo")
        XCTAssertEqual(branch, RemoteGit.BranchInfo(name: "main", ahead: 2, behind: 1))
        let status = try await git.status(repoPath: "/repo")
        XCTAssertEqual(status.first?.status, .modified)
        let diff = try await git.diff(repoPath: "/repo", file: "Sources/App.swift", status: .modified)
        XCTAssertTrue(diff.contains("+new"))
        let commits = try await git.log(repoPath: "/repo")
        XCTAssertEqual(commits.first?.hash, "abc1234")
        let branches = try await git.branches(repoPath: "/repo")
        XCTAssertEqual(branches.first?.isCurrent, true)

        do {
            _ = try await git.commit(repoPath: "/repo", message: "   ")
            XCTFail("empty commit message should throw")
        } catch let err as RemoteGit.GitError {
            XCTAssertEqual(err, .emptyMessage)
        }
        let commitOut = try await git.commit(repoPath: "/repo", message: "feat: stage 6")
        XCTAssertTrue(commitOut.contains("abc1234"))
        conn.close()
    }

    func testDedupeHistoryPrefixAvoidsCuttingInsideAnsiSequence() {
        let prefix = Data("hello\n\u{1B}[38;2;255;0;0mRED".utf8)
        let deduped = TerminalSession.dedupeHistoryPrefix(prefix, liveDelta: 8)
        XCTAssertEqual(String(decoding: deduped, as: UTF8.self), "hello\n")
    }

    func testRequestOlderHistoryLoadsAllRemainingChunksInOneCallAndReplaysOnce() async throws {
        let wire = FakeWire.admitting()
        let fullBuffer = Data((0..<4).map { idx in
            String(repeating: "BLK\(idx)_LINE\r\n", count: 25) // ~275 bytes per block, 4 blocks = ~1100 bytes
        }.joined().utf8)
        let blockSize = fullBuffer.count / 4
        let tailSlice = Data(fullBuffer.suffix(blockSize))

        var requestedHaves: [Int] = []
        wire.ackReply = { event, items in
            let dict = items.first as? [String: Any] ?? [:]
            switch event {
            case "joinSession":
                wire.deliver("output", [[
                    "sessionId": "s-hist",
                    "enc": "bin",
                    "replay": true,
                    "seq": 10,
                    "data": tailSlice,
                ]])
                return [["success": true, "name": "Hist", "cwd": "/tmp", "total": fullBuffer.count, "replaySize": tailSlice.count, "seq": 10] as [String: Any]]
            case "requestHistory":
                let have = dict["have"] as? Int ?? 0
                requestedHaves.append(have)
                let end = max(0, fullBuffer.count - have)
                let start = max(0, end - blockSize)
                let slice = Data(fullBuffer[start..<end])
                let remaining = start
                wire.deliver("output", [[
                    "sessionId": "s-hist",
                    "enc": "bin",
                    "isHistoryPrefix": true,
                    "part": 0,
                    "parts": 1,
                    "data": slice,
                ]])
                return [["success": true, "prefixLen": slice.count, "total": fullBuffer.count, "remaining": remaining] as [String: Any]]
            default:
                return [["success": true]]
            }
        }

        let conn = try await makeAdmittedConnection(wire: wire)
        let session = TerminalSession.attach(to: "s-hist", on: conn)
        var replayedHistories: [Data] = []
        session.onHistoryReplay = { replayedHistories.append($0) }

        _ = try await session.join(cols: 80, rows: 24)
        XCTAssertTrue(session.hasMoreHistory)

        let loaded = try await session.requestOlderHistory()
        XCTAssertTrue(loaded)
        XCTAssertEqual(requestedHaves.count, 3, "should fetch all 3 older chunks in one call")
        XCTAssertFalse(session.hasMoreHistory, "no remaining history after single full load")
        XCTAssertEqual(replayedHistories.count, 1, "should splice and replay once after collecting all chunks")
        XCTAssertEqual(replayedHistories.first, fullBuffer, "reassembled buffer must match complete host history in order")
        conn.close()
    }

    func testColdStartCoalescesMultiSliceReplayAndDeduplicatesRacingLiveOutput() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            if event == "joinSession" {
                // Simulate daemon emitting: modeRestore + 2 replay slices at seq 50 + racing live duplicate seq 50 + new live seq 51 BEFORE ack.
                wire.deliver("output", [[
                    "sessionId": "s-cold",
                    "enc": "bin",
                    "replay": true,
                    "modeRestore": true,
                    "seq": 50,
                    "data": Data("\u{1B}[?1006h".utf8),
                ]])
                wire.deliver("output", [[
                    "sessionId": "s-cold",
                    "enc": "bin",
                    "replay": true,
                    "seq": 50,
                    "data": Data("LINE_1\r\nLINE_2\r\n".utf8),
                ]])
                wire.deliver("output", [[
                    "sessionId": "s-cold",
                    "enc": "bin",
                    "seq": 50,
                    "data": Data("DUPLICATE_TAIL_ALREADY_IN_REPLAY".utf8),
                ]])
                wire.deliver("output", [[
                    "sessionId": "s-cold",
                    "enc": "bin",
                    "replay": true,
                    "seq": 50,
                    "data": Data("LINE_3\r\n".utf8),
                ]])
                wire.deliver("output", [[
                    "sessionId": "s-cold",
                    "enc": "bin",
                    "seq": 51,
                    "data": Data("LIVE_AFTER_REPLAY\r\n".utf8),
                ]])
                return [["success": true, "name": "Cold", "cwd": "/tmp", "total": 24, "replaySize": 24, "seq": 51] as [String: Any]]
            }
            return [["success": true]]
        }
        let conn = try await makeAdmittedConnection(wire: wire)
        let session = TerminalSession.attach(to: "s-cold", on: conn)
        var events: [String] = []
        session.onReset = { events.append("RESET") }
        session.onReplayData = { events.append("REPLAY:" + String(decoding: $0, as: UTF8.self)) }
        session.onData = { events.append("LIVE:" + String(decoding: $0, as: UTF8.self)) }

        _ = try await session.join(cols: 44, rows: 32)
        XCTAssertEqual(events, [
            "RESET",
            "REPLAY:\u{1B}[?1006hLINE_1\r\nLINE_2\r\nLINE_3\r\n",
            "LIVE:LIVE_AFTER_REPLAY\r\n",
        ], "multi-slice replay must coalesce atomically after one reset, drop duplicate seq 50, and flush seq 51 in order")
        conn.close()
    }

    func testFailedJoinPreservesCachedPreviewWithoutEmittingReset() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            if event == "joinSession" {
                return [["success": false, "error": "Session not found"] as [String: Any]]
            }
            return [["success": true]]
        }
        let conn = try await makeAdmittedConnection(wire: wire)
        let session = TerminalSession.attach(to: "missing", on: conn)
        var resets = 0
        session.onReset = { resets += 1 }
        do {
            _ = try await session.join(cols: 80, rows: 24)
            XCTFail("expected badReply")
        } catch let err as HostError {
            if case .badReply = err {} else { XCTFail("unexpected error: \(err)") }
        }
        XCTAssertEqual(resets, 0, "failed join must not clear cached cold-start preview")
        conn.close()
    }
}
