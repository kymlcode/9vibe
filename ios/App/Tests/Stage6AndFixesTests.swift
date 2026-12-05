import XCTest
@testable import VibeApp
import VibeProtocol
import VibeTransport
import VibeTransportTesting

@MainActor
final class Stage6AndFixesTests: XCTestCase {
    private func makeSession(wire: FakeWire) async throws -> HostSession {
        let profile = HostProfile(
            id: UUID(),
            name: "Test Mac",
            serverURL: URL(string: "http://127.0.0.1:2308")!,
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            hostX25519: nil,
            addedAt: Date()
        )
        let secrets = InMemorySecretStore()
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let session = HostSession(profile: profile, deviceId: "ios-app-test", secrets: secrets, makeWire: { _ in wire })
        await session.connect()
        return session
    }

    func testRemoteDesktopModelPersistsSelectedMonitorAcrossInstances() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            if event == "getSessions" { return [[]] }
            if event == "getWorkspaces" { return [[]] }
            return [["success": true]]
        }
        let session = try await makeSession(wire: wire)
        defer {
            UserDefaults.standard.removeObject(forKey: "remoteDesktopMonitor.\(session.profile.id.uuidString)")
            session.disconnect()
        }

        let model1 = RemoteDesktopModel(host: session)
        model1.appeared(hidden: false)
        model1.selectMonitor(1)
        XCTAssertEqual(model1.activeMonitor, 1)
        XCTAssertEqual(session.remoteDesktop.preferredMonitorIndex, 1)
        model1.disappeared()

        // Simulating returning to Remote Desktop with a brand-new RemoteDesktopModel instance preserves Monitor #2!
        let model2 = RemoteDesktopModel(host: session)
        XCTAssertEqual(model2.activeMonitor, 1)
        XCTAssertEqual(session.remoteDesktop.preferredMonitorIndex, 1)
    }

    /// Roadmap 1.7: the tab and a canvas block share one desktop session; whichever takes it over says what its own view shows.
    func testTheViewThatTakesTheDesktopOverSaysWhichPartItShows() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            if event == "getSessions" || event == "getWorkspaces" { return [[]] }
            return [["success": true]]
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }
        guard !DesktopVideoPlayer.codecs.isEmpty else { throw XCTSkip("no video decoder here") }
        let part = DesktopVideoPacket.Region(x: 0.2, y: 0, w: 0.5, h: 1)
        let tab = RemoteDesktopModel(host: session), block = RemoteDesktopModel(host: session)
        tab.appeared(hidden: false)
        block.shownRegionChanged(nil)                                 // laid out while the tab owns it: not sent
        tab.shownRegionChanged(part)
        XCTAssertEqual(session.remoteDesktop.videoRegion, part)
        tab.disappeared()
        block.appeared(hidden: false)
        XCTAssertNil(session.remoteDesktop.videoRegion, "the block shows the whole screen")
        block.disappeared()
        tab.appeared(hidden: false)
        XCTAssertEqual(session.remoteDesktop.videoRegion, part, "and the tab still its part")
        tab.disappeared()
    }

    func testFilesModelProjectSearchRunsAndClearsCleanly() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions", "getWorkspaces":
                return [[]]
            case "getFiles":
                return [["success": true, "currentPath": "/repo", "parentPath": "/", "files": [], "truncated": false]]
            case "searchFiles":
                return [["success": true, "files": [
                    ["name": "GitView.swift", "path": "/repo/ios/GitView.swift", "type": "file", "size": 512],
                ]]]
            case "searchInFiles":
                return [["success": true, "results": [
                    ["path": "/repo/ios/GitView.swift", "matches": [
                        ["line": 42, "column": 1, "lineText": "struct GitView: View {", "matchLength": 7],
                    ]],
                ]]]
            default:
                return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        let model = FilesModel(files: session.files)
        await model.open("/repo")

        await model.runProjectSearch(query: "Git", scope: .files)
        XCTAssertEqual(model.fileSearchHits.count, 1)
        XCTAssertEqual(model.fileSearchHits.first?.relativePath, "ios/GitView.swift")

        await model.runProjectSearch(query: "GitView", scope: .code, caseSensitive: true)
        XCTAssertEqual(model.codeSearchResults.count, 1)
        XCTAssertEqual(model.codeSearchResults.first?.matches.first?.line, 42)

        model.clearProjectSearch()
        XCTAssertTrue(model.fileSearchHits.isEmpty)
        XCTAssertTrue(model.codeSearchResults.isEmpty)
    }

    func testGitModelLoadsRepoStatusCommitsAndHandlesNonRepo() async throws {
        let wire = FakeWire.admitting()
        var isRepo = true
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions", "getWorkspaces":
                return [[]]
            case "gitScanRepos":
                return [["success": true, "repos": isRepo ? [["path": "/repo", "name": "repo", "branch": "main", "changedCount": 1]] : []]]
            case "gitBranch":
                if isRepo { return [["success": true, "branch": "main", "ahead": 1, "behind": 0]] }
                return [["success": false, "error": "Not a git repository"]]
            case "gitStatus":
                return [["success": true, "files": [["status": "M", "path": "README.md", "added": 3, "deleted": 1]]]]
            case "gitLog":
                return [["success": true, "commits": [["hash": "1234567", "message": "initial commit"]]]]
            case "gitAdd", "gitCommit":
                return [["success": true, "output": "ok"]]
            default:
                return [["success": true]]
            }
        }
        let session = try await makeSession(wire: wire)
        defer { session.disconnect() }

        let gitModel = GitModel(git: session.git, files: session.files)
        await gitModel.load(initialPath: "/repo")
        XCTAssertFalse(gitModel.notARepo)
        XCTAssertEqual(gitModel.branch?.name, "main")
        XCTAssertEqual(gitModel.files.count, 1)
        XCTAssertEqual(gitModel.commits.count, 1)

        let emptyCommit = await gitModel.commit(message: "   ")
        XCTAssertFalse(emptyCommit)
        XCTAssertNotNil(gitModel.errorMessage)

        let okCommit = await gitModel.commit(message: "ship stage 6", stageAllFirst: true)
        XCTAssertTrue(okCommit)

        isRepo = false
        await gitModel.load(initialPath: "/tmp/plain")
        XCTAssertTrue(gitModel.notARepo)
    }

    func testSanitizeReplayStripsEraseScrollbackAndClosesUnterminatedSyncOutput() {
        let raw = Data("line1\r\n\u{1B}[2J\u{1B}[3J\u{1B}[H\u{1B}[36mcolor\u{1B}[0m\u{1B}[?2026hframe".utf8)
        let sanitized = HostTerminalView.sanitizeReplayForScrollback(raw)
        let text = String(decoding: sanitized, as: UTF8.self)
        XCTAssertFalse(text.contains("\u{1B}[3J"), "CSI 3 J must be stripped so replayed scrollback is preserved")
        XCTAssertTrue(text.contains("\u{1B}[2J"), "CSI 2 J screen clear must stay intact")
        XCTAssertTrue(text.contains("\u{1B}[36mcolor\u{1B}[0m"), "ANSI SGR color codes must stay intact")
        XCTAssertTrue(text.hasSuffix("\u{1B}[?2026l"), "unterminated DEC 2026 synchronized output must be closed")

        let balanced = Data("\u{1B}[?2026hhello\u{1B}[?2026l".utf8)
        let balancedOut = String(decoding: HostTerminalView.sanitizeReplayForScrollback(balanced), as: UTF8.self)
        XCTAssertEqual(balancedOut, "\u{1B}[?2026hhello\u{1B}[?2026l", "already-closed sync output must not append duplicate end marker")
    }

    func testAlternateScreenYieldsScrollViewPanGestureSoAltScrollCanScrollUp() {
        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 600))
        XCTAssertFalse(view.getTerminal().isCurrentBufferAlternate)
        XCTAssertTrue(view.gestureRecognizerShouldBegin(view.panGestureRecognizer), "normal buffer keeps native UIScrollView scrolling")

        view.feed(text: "\u{1B}[?1049hAlt screen TUI")
        XCTAssertTrue(view.getTerminal().isCurrentBufferAlternate)
        XCTAssertFalse(view.gestureRecognizerShouldBegin(view.panGestureRecognizer), "alternate buffer yields vertical drags to altScrollPan instead of locking scroll")
        XCTAssertFalse(view.alwaysBounceVertical)

        view.feed(text: "\u{1B}[?1049l")
        XCTAssertFalse(view.getTerminal().isCurrentBufferAlternate)
        XCTAssertTrue(view.alwaysBounceVertical)
    }

    func testBindIfPossibleDoesNotSendRedundantResizeWhenJoinSizeUnchanged() async throws {
        let wire = FakeWire.admitting()
        wire.ackReply = { event, _ in
            switch event {
            case "getSessions":
                return [[["id": "s1", "name": "Term 1", "cwd": "/tmp"] as [String: Any]]]
            case "getWorkspaces":
                return [[]]
            case "joinSession":
                return [["success": true, "name": "Term 1", "cwd": "/tmp", "total": 10, "replaySize": 10, "seq": 1] as [String: Any]]
            default:
                return [["success": true]]
            }
        }
        let secrets = InMemorySecretStore()
        let profile = HostProfile(
            id: UUID(),
            name: "Mac",
            serverURL: URL(string: "http://127.0.0.1:2308")!,
            apiKeyHead: "sk-abcd1234-qrstuvwx",
            hostX25519: nil,
            addedAt: Date()
        )
        try secrets.set("mnpqrstu", for: profile.secretAccount)
        let session = HostSession(profile: profile, deviceId: "dev-1", secrets: secrets, makeWire: { _ in wire })
        await session.connect()
        XCTAssertEqual(session.phase, .connected)

        final class DummySink: TerminalSink {
            func feed(_ data: Data) {}
            func feedReplay(_ data: Data) {}
            func reset() {}
        }
        let sink = DummySink()
        let pane = session.pane(UUID(), preferring: "s1")
        await pane.bind(sink: sink, cols: 44, rows: 32)
        XCTAssertEqual(wire.emitted("joinSession").count, 1)
        XCTAssertEqual(wire.emitted("resize").count, 0, "joinSession already carries (cols, rows) — must not fire a redundant resize SIGWINCH")
        session.disconnect()
    }

    func testPullDownAtTopTriggersLoadOlderHistoryAndPreservesReadingPosition() {
        let view = HostTerminalView(frame: CGRect(x: 0, y: 0, width: 360, height: 480))
        view.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(HostTerminalView.scrollbackLines, 50_000)

        var triggerCount = 0
        var lastProgress: CGFloat = 0
        view.onPullToLoadOlderHistory = { triggerCount += 1 }
        view.onPullDownProgressChanged = { lastProgress = $0 }

        // When no older history exists, pulling down must not trigger.
        view.canPullToLoadOlderHistory = false
        view.handlePullToLoadOffset(-60, activeDrag: true)
        view.handlePullToLoadDragEnded(currentOffsetY: -60, willDecelerate: false)
        XCTAssertEqual(triggerCount, 0)

        // When older history exists, dragging past threshold fires once per drag.
        view.canPullToLoadOlderHistory = true
        view.handlePullToLoadOffset(-20, activeDrag: true)
        XCTAssertEqual(triggerCount, 0)
        XCTAssertGreaterThan(lastProgress, 0.3)

        view.handlePullToLoadOffset(HostTerminalView.pullToLoadTriggerOffset, activeDrag: true)
        view.handlePullToLoadOffset(-80, activeDrag: true)
        XCTAssertEqual(triggerCount, 1, "active pull past threshold fires once per drag")
        view.handlePullToLoadDragEnded(currentOffsetY: -80, willDecelerate: false)
        XCTAssertEqual(triggerCount, 1)

        // Releasing after a moderate pull (>= release threshold) triggers on release.
        view.handlePullToLoadOffset(HostTerminalView.pullToLoadReleaseOffset, activeDrag: true)
        XCTAssertEqual(triggerCount, 1)
        view.handlePullToLoadDragEnded(currentOffsetY: HostTerminalView.pullToLoadReleaseOffset, willDecelerate: false)
        XCTAssertEqual(triggerCount, 2, "release past release threshold triggers load")

        // Prepending older history grows contentSize and keeps reading position anchored.
        let recent = Data((1...40).map { "RECENT_\($0)\r\n" }.joined().utf8)
        view.feedWithScrollGuard(byteArray: ArraySlice([UInt8](recent)))
        view.layoutIfNeeded()
        let oldHeight = view.contentSize.height
        view.setContentOffset(CGPoint(x: 0, y: 0), animated: false)
        XCTAssertTrue(view.isScrolledFromBottom)

        let older = Data((1...120).map { "OLDER_\($0)\r\n" }.joined().utf8)
        var combined = Data()
        combined.append(older)
        combined.append(recent)
        view.replaceBufferPreservingReadingPosition(combined)
        XCTAssertGreaterThan(view.contentSize.height, oldHeight)
        XCTAssertGreaterThan(view.contentOffset.y, 0, "reading position should shift down by prepended history height")
    }
}
