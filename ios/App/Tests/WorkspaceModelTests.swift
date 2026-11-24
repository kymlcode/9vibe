import VibeProtocol
import VibeTransport
import VibeTransportTesting
import VibeWorkspace
import XCTest
@testable import VibeApp

/// The workspace on a computer: its layout file, and the terminal blocks tied to the live connection.
@MainActor
final class WorkspaceModelTests: XCTestCase {
    let profile = HostProfile(id: UUID(), name: "Mac", serverURL: URL(string: "http://10.0.0.2:2308")!,
                              apiKeyHead: "sk-abcd1234-qrstuvwx", hostX25519: nil, addedAt: Date())
    let fast = HostSession.Timing(openTimeout: 0.3, probeTimeout: 0.2, reconnectDelays: [0.02])
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ws-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func session(_ world: HostSessionTests.World) -> HostSession {
        let store = InMemorySecretStore()
        try? store.set("mnpqrstu", for: profile.secretAccount)
        return HostSession(profile: profile, deviceId: "ios-test", secrets: store, makeWire: { _ in world.make() }, timing: fast)
    }

    // MARK: the file

    func testALayoutIsSavedPerComputerAndReadBack() throws {
        let store = WorkspaceStore(directory: dir)
        var w = Workspace.starting(with: .terminal(sessionID: "s1"))
        w.add(.files(path: "/tmp"))
        try store.save(w, for: profile.id)
        XCTAssertEqual(store.load(for: profile.id), w)
        XCTAssertNil(store.load(for: UUID()), "another computer has none")
        store.remove(for: profile.id)
        XCTAssertNil(store.load(for: profile.id))
    }

    func testAnUnreadableLayoutIsMovedAsideNotDeleted() throws {
        let store = WorkspaceStore(directory: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"version": 99, "blocks": []}"#.utf8).write(to: store.url(for: profile.id))
        XCTAssertNil(store.load(for: profile.id), "a file from a newer app opens as a fresh layout")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.filter { $0.contains("corrupt") }.count, 1, "kept for inspection")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(for: profile.id).path))
    }

    func testTheStoreSitsNextToTheComputerList() {
        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        XCTAssertEqual(WorkspaceStore(beside: profiles).directory.standardizedFileURL.path, dir.appendingPathComponent("workspaces").standardizedFileURL.path)
    }

    // MARK: the model

    func testAComputerOpenedTheFirstTimeShowsOneTerminalAndRemembersWhichOne() async throws {
        let world = HostSessionTests.World()
        let s = session(world)
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: s, store: store)
        XCTAssertEqual(model.workspace.blocks.map(\.kind), [.terminal(sessionID: nil)])
        await s.connect()
        XCTAssertEqual(model.workspace.blocks.map(\.kind), [.terminal(sessionID: "session-1")])
        XCTAssertEqual(store.load(for: profile.id)?.blocks.map(\.kind), [.terminal(sessionID: "session-1")], "saved")
    }

    func testTheNextVisitReopensTheSameTerminalsInTheSameBlocks() async throws {
        let world = HostSessionTests.World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let store = WorkspaceStore(directory: dir)
        var saved = Workspace.starting(with: .terminal(sessionID: "session-2"))
        let second = saved.add(.terminal(sessionID: "session-1"))!
        try store.save(saved, for: profile.id)
        let s = session(world)
        let model = WorkspaceModel(session: s, store: store)
        await s.connect()
        XCTAssertEqual(model.pane(for: saved.blocks[0].id)?.terminalID, "session-2")
        XCTAssertEqual(model.pane(for: second)?.terminalID, "session-1")
    }

    func testAddingAndRemovingBlocks() async throws {
        let world = HostSessionTests.World()
        world.sessions = [["id": "session-1", "name": "a"], ["id": "session-2", "name": "b"]]
        let s = session(world)
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: s, store: store)
        await s.connect()
        // Both live host terminals are synced into the canvas automatically.
        XCTAssertEqual(model.workspace.blocks.count, 2)
        XCTAssertEqual(model.workspace.holder(of: "session-1"), model.workspace.blocks[0].id)
        XCTAssertEqual(model.workspace.holder(of: "session-2"), model.workspace.blocks[1].id)
        XCTAssertTrue(model.add(.desktop))
        XCTAssertFalse(model.add(.desktop), "one remote desktop per workspace")
        let second = model.workspace.blocks[1].id
        model.remove(second)
        XCTAssertNil(model.pane(for: second), "its pane is gone, the terminal keeps running on the computer")
        XCTAssertTrue(world.wires[0].emitted("deleteSession").isEmpty)
        XCTAssertEqual(store.load(for: profile.id)?.blocks.count, 2)
        // Refreshing does not resurrect a terminal the user explicitly removed from the canvas.
        await s.refreshTerminals()
        XCTAssertEqual(model.workspace.blocks.count, 2)
        // Opening it again from the Hub brings it right back.
        model.openTerminal("session-2")
        XCTAssertNotNil(model.workspace.holder(of: "session-2"))
    }

    func testAFolderOpenedInAFilesBlockIsRemembered() throws {
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: session(HostSessionTests.World()), store: store)
        model.add(.files(path: nil))
        let files = model.workspace.blocks[1].id
        model.update { $0.setFilesPath(files, path: "/Users/me/src") }
        XCTAssertEqual(store.load(for: profile.id)?.block(files)?.kind, .files(path: "/Users/me/src"))
        model.update(save: false) { $0.setFilesPath(files, path: "/elsewhere") }
        XCTAssertEqual(store.load(for: profile.id)?.block(files)?.kind, .files(path: "/Users/me/src"), "not saved mid-drag")
    }

    func testRemovingAComputerRemovesItsLayout() throws {
        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let app = AppModel(store: profiles, secrets: InMemorySecretStore())
        let added = try app.add(HostDraft(name: "Mac", address: "http://10.0.0.2:2308", key: "sk-abcd1234-qrstuvwx-mnpqrstu", hostKey: ""))
        app.open(added)
        XCTAssertNotNil(app.workspace)
        app.workspace?.persist()
        let workspaces = WorkspaceStore(beside: profiles)
        XCTAssertNotNil(workspaces.load(for: added.id))
        app.delete(added)
        XCTAssertNil(app.workspace)
        XCTAssertNil(workspaces.load(for: added.id))
    }

    func testAgentKindIdentifiesClaudeCodexAndCleansEmojiPrefix() {
        XCTAssertEqual(AgentKind.from(agent: "claude", title: "Remote_basic"), .claude)
        XCTAssertEqual(AgentKind.from(agent: "claude-ui", title: "Task"), .claude)
        XCTAssertEqual(AgentKind.from(agent: "codex", title: "Session"), .codex)
        XCTAssertEqual(AgentKind.from(agent: "antigravity", title: "Task"), .antigravity)
        XCTAssertEqual(AgentKind.from(agent: "agy", title: "Task"), .antigravity)
        XCTAssertEqual(AgentKind.from(agent: nil, title: "✳ My Claude Task"), .claude)
        XCTAssertEqual(AgentKind.from(agent: nil, title: "Term 14"), .terminal)
        XCTAssertEqual(AgentKind.cleanTitle("✳️ Remote_basic", kind: .claude), "Remote_basic")
        XCTAssertEqual(AgentKind.cleanTitle("✳ AI编程", kind: .claude), "AI编程")
        XCTAssertEqual(AgentKind.cleanTitle("Term 14", kind: .terminal), "Term 14")
    }

    func testTerminalSettingsClampFontSize() {
        let s = TerminalSettings()
        s.fontSize = 5
        XCTAssertEqual(s.fontSize, TerminalSettings.minFontSize)
        s.fontSize = 40
        XCTAssertEqual(s.fontSize, TerminalSettings.maxFontSize)
        s.fontSize = 14
    }

    func testThemeLibraryAndDayNightDualSlotSwitching() {
        XCTAssertGreaterThanOrEqual(TerminalTheme.catalog.count, 15)
        let families = Set(TerminalTheme.catalog.map(\.family))
        for required in ["Ayu", "Catppuccin", "Dracula", "Everforest", "Cobalt2", "Seoul256", "Apprentice"] {
            XCTAssertTrue(families.contains(required), "Missing required theme family \(required)")
        }
        XCTAssertTrue(TerminalTheme.catalog.contains { !$0.isLight })
        XCTAssertTrue(TerminalTheme.catalog.contains { $0.isLight })
        for theme in TerminalTheme.catalog {
            XCTAssertEqual(theme.ansi.count, 16, "\(theme.id) should have full 16-color ANSI palette")
            XCTAssertEqual(theme.corePalette8.count, 8)
            XCTAssertEqual(theme.swiftTermPalette.count, 16)
        }

        let s = TerminalSettings()
        let prevDay = s.dayThemeID
        let prevNight = s.nightThemeID
        let prevMode = s.appearanceMode
        defer {
            s.dayThemeID = prevDay
            s.nightThemeID = prevNight
            s.appearanceMode = prevMode
        }

        let ayuLight = TerminalTheme.byID("ayu-light")!
        let dracula = TerminalTheme.byID("dracula")!
        s.assign(ayuLight, to: .day)
        s.assign(dracula, to: .night)

        s.appearanceMode = .system
        s.systemIsLight = true
        XCTAssertEqual(s.activeTheme.id, "ayu-light")
        XCTAssertEqual(s.appTheme, .day, "App chrome stays on neutral Day theme")
        s.systemIsLight = false
        XCTAssertEqual(s.activeTheme.id, "dracula")
        XCTAssertEqual(s.appTheme, .night, "App chrome stays on neutral Night theme")

        s.appearanceMode = .day
        XCTAssertEqual(s.activeTheme.id, "ayu-light")
        XCTAssertEqual(s.appTheme, .day)
        s.appearanceMode = .night
        s.systemIsLight = true
        XCTAssertEqual(s.activeTheme.id, "dracula")
        XCTAssertEqual(s.appTheme, .night)
    }

    func testPointerAccelerationIsPreciseWhenSlowAndFastWhenSwiping() {
        let slow = PointerAcceleration.gain(pointsPerSecond: 30)
        let medium = PointerAcceleration.gain(pointsPerSecond: 250)
        let fast = PointerAcceleration.gain(pointsPerSecond: 900)
        XCTAssertLessThan(slow, 0.85, "Slow movement stays sub-1x for pixel precision")
        XCTAssertGreaterThan(medium, slow)
        XCTAssertGreaterThan(fast, 1.8, "Fast swipe accelerates across wide displays")
        XCTAssertEqual(PointerAcceleration.gain(pointsPerSecond: .nan), 0.65)
    }

    func testHostSessionSnapshotCacheRoundTrip() {
        let id = UUID()
        let terminals = [
            TerminalSession.Summary(id: "t1", name: "Claude", cwd: "/tmp/app", workspaceId: "w1", agent: "claude")
        ]
        let workspaces = [
            TerminalSession.HostWorkspace(id: "w1", name: "MyApp", path: "/tmp/app")
        ]
        HostSessionSnapshotCache.save(terminals: terminals, workspaces: workspaces, for: id)
        let loaded = HostSessionSnapshotCache.load(for: id)
        XCTAssertEqual(loaded?.terminals, terminals)
        XCTAssertEqual(loaded?.workspaces, workspaces)
    }

    func testOpenTerminalFocusesExistingOrSwitchesCurrentBlock() async throws {
        let world = HostSessionTests.World()
        world.sessions = [
            ["id": "session-1", "name": "Term 1", "agent": "claude", "workspaceId": "ws-1"],
            ["id": "session-2", "name": "Term 2", "agent": "codex", "workspaceId": "ws-1"]
        ]
        let s = session(world)
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: s, store: store)
        await s.connect()
        XCTAssertEqual(s.summary(for: "session-1")?.agent, "claude")
        XCTAssertEqual(s.summary(for: "session-2")?.agent, "codex")
        model.openTerminal("session-2")
        XCTAssertEqual(model.workspace.focused, model.workspace.holder(of: "session-2"))
        // Destroying session-2 on the host removes its block from the canvas automatically.
        await s.destroyTerminal("session-2")
        XCTAssertNil(model.workspace.holder(of: "session-2"))
        XCTAssertEqual(model.workspace.blocks.count, 1)
    }

    func testRenameComputerPersistsAndUpdatesOpenSession() throws {
        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let app = AppModel(store: profiles, secrets: InMemorySecretStore())
        let added = try app.add(HostDraft(name: "Old Name", address: "http://10.0.0.2:2308", key: "sk-abcd1234-qrstuvwx-mnpqrstu", hostKey: ""))
        app.open(added)
        app.rename(added, to: "Studio Pro")
        XCTAssertEqual(app.profiles.first?.name, "Studio Pro")
        XCTAssertEqual(app.session?.profile.name, "Studio Pro")
        XCTAssertEqual(profiles.load().profiles.first?.name, "Studio Pro")
    }

    func testMultiComputerWorkspaceManagesIndependentSessionsAndSwitchesComputers() async throws {
        let profileB = HostProfile(id: UUID(), name: "Linux Box", serverURL: URL(string: "http://10.0.0.3:2308")!,
                                   apiKeyHead: "sk-bbbb1234-qrstuvwx", hostX25519: nil, addedAt: Date())
        let worldA = HostSessionTests.World()
        worldA.sessions = [["id": "session-1", "name": "Mac Term"]]
        let worldB = HostSessionTests.World()
        worldB.sessions = [["id": "session-1", "name": "Linux Term"]]

        let sA = session(worldA)
        let storeB = InMemorySecretStore()
        try storeB.set("mnpqrstu", for: profileB.secretAccount)
        let sB = HostSession(profile: profileB, deviceId: "ios-test", secrets: storeB, makeWire: { _ in worldB.make() }, timing: fast)

        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: sA, store: store) { id in
            if id == sA.profile.id { return sA }
            if id == sB.profile.id { return sB }
            return nil
        }

        await sA.connect()
        await sB.connect()

        XCTAssertFalse(model.isMultiComputer)
        XCTAssertTrue(model.add(.terminal(sessionID: "session-1"), on: profileB.id))
        XCTAssertTrue(model.isMultiComputer)

        let blockA = model.workspace.blocks[0]
        let blockB = model.workspace.blocks[1]
        XCTAssertEqual(model.effectiveComputerID(for: blockA), profile.id)
        XCTAssertEqual(model.effectiveComputerID(for: blockB), profileB.id)
        XCTAssertEqual(model.pane(for: blockA.id)?.terminalID, "session-1")
        XCTAssertEqual(model.pane(for: blockB.id)?.terminalID, "session-1")
        XCTAssertTrue(model.session(for: blockA) === sA)
        XCTAssertTrue(model.session(for: blockB) === sB)

        // Each computer can have its own Remote Desktop block in the same workspace.
        XCTAssertTrue(model.add(.desktop, on: profile.id))
        XCTAssertTrue(model.add(.desktop, on: profileB.id))
        XCTAssertFalse(model.add(.desktop, on: profileB.id), "second desktop on the same computer is refused")

        // Switching blockB back to computer A releases its pane on B and attaches a pane on A.
        XCTAssertTrue(model.switchComputer(of: blockB.id, to: profile.id))
        XCTAssertNil(sB.panes.first { $0.id == blockB.id })
        XCTAssertNotNil(sA.panes.first { $0.id == blockB.id })

        // Removing all blocks of computer B cleans up its desktop block while keeping computer A intact.
        model.removeBlocks(on: profileB.id)
        XCTAssertFalse(model.isMultiComputer)
        XCTAssertEqual(model.workspace.blocks.filter { $0.computerID == profileB.id }.count, 0)
    }

    func testAppModelKeepsMultipleComputerSessionsAliveAndAddsSecondaryTerminalToWorkspace() throws {
        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let app = AppModel(store: profiles, secrets: InMemorySecretStore())
        let mac = try app.add(HostDraft(name: "Mac Studio", address: "http://10.0.0.2:2308", key: "sk-aaaa1234-qrstuvwx-mnpqrstu", hostKey: ""))
        let linux = try app.add(HostDraft(name: "Linux Box", address: "http://10.0.0.3:2308", key: "sk-bbbb1234-qrstuvwx-mnpqrstu", hostKey: ""))

        app.activate(mac, connect: false)
        let linuxSession = app.session(for: linux.id, connect: false)
        XCTAssertNotNil(linuxSession)
        XCTAssertEqual(app.sessions.count, 2, "both computer sessions live simultaneously")

        // Adding a terminal from Linux Box mixes it into Mac Studio's open workspace.
        app.addTerminalToCanvas("linux-term-1", on: linux)
        XCTAssertEqual(app.workspace?.isMultiComputer, true)
        XCTAssertEqual(app.workspace?.workspace.holder(of: "linux-term-1", on: linux.id) != nil, true)

        // Deleting Linux Box disconnects only Linux Box and removes only Linux Box's blocks.
        app.delete(linux)
        XCTAssertNil(app.sessions[linux.id])
        XCTAssertNotNil(app.sessions[mac.id])
        XCTAssertEqual(app.workspace?.isMultiComputer, false)
    }

    func testNoteAndPortBlocksPersistWithWorkspaceLayout() throws {
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: session(HostSessionTests.World()), store: store)
        model.addNote(title: "Ops", text: "Check logs")
        model.openPort(3000, path: "/health")
        let noteID = model.workspace.blocks.first { $0.kind.isNote }!.id
        let portID = model.workspace.blocks.first { if case .port = $0.kind { return true } else { return false } }!.id

        model.update { $0.setNote(noteID, title: "Ops v2", text: "All green") }
        model.update { $0.setPort(portID, number: 5173, path: "/ui") }

        let loaded = store.load(for: profile.id)
        XCTAssertEqual(loaded?.block(noteID)?.kind, .note(title: "Ops v2", text: "All green"))
        XCTAssertEqual(loaded?.block(portID)?.kind, .port(number: 5173, path: "/ui"))
    }

    func testWorkspaceSyncPushesAndLiveUpdatesAcrossTwoConnectedDevices() async throws {
        let world = HostSessionTests.World()
        let dirA = dir.appendingPathComponent("device-a", isDirectory: true)
        let dirB = dir.appendingPathComponent("device-b", isDirectory: true)
        let storeA = WorkspaceStore(directory: dirA)
        let storeB = WorkspaceStore(directory: dirB)

        let secretsA = InMemorySecretStore()
        try secretsA.set("mnpqrstu", for: profile.secretAccount)
        let sessionA = HostSession(profile: profile, deviceId: "ios-phone-a", secrets: secretsA, makeWire: { _ in world.make() }, timing: fast)

        let secretsB = InMemorySecretStore()
        try secretsB.set("mnpqrstu", for: profile.secretAccount)
        let sessionB = HostSession(profile: profile, deviceId: "ios-ipad-b", secrets: secretsB, makeWire: { _ in world.make() }, timing: fast)

        var clock: Int64 = 10_000
        let tick = { () -> Int64 in clock += 100; return clock }

        let modelA = WorkspaceModel(session: sessionA, store: storeA)
        modelA.syncDebounceNanoseconds = 0
        modelA.nowMs = tick

        await sessionA.connect()
        await modelA.syncNow()
        XCTAssertEqual(modelA.syncStatus, .synced(revision: 1))

        // Device A adds a Note and a Port page -> pushes rev 2 to the host.
        modelA.addNote(title: "Runbook", text: "Step 1: check pods")
        modelA.openPort(5173, path: "/admin")
        await modelA.pushNow()
        let noteID = try XCTUnwrap(modelA.workspace.blocks.first { $0.kind.isNote }?.id)
        XCTAssertGreaterThanOrEqual(world.workspaceRevision, 2)

        // Device B connects fresh -> pulls Device A's Note and Port page automatically!
        let modelB = WorkspaceModel(session: sessionB, store: storeB)
        modelB.syncDebounceNanoseconds = 0
        modelB.nowMs = tick
        await sessionB.connect()
        await modelB.syncNow()

        XCTAssertEqual(modelB.workspace.block(noteID)?.kind, .note(title: "Runbook", text: "Step 1: check pods"))
        XCTAssertTrue(modelB.workspace.blocks.contains { $0.kind == .port(number: 5173, path: "/admin") })

        // Device A edits the Note live -> host broadcasts workspace:updated -> Device B receives it live!
        modelA.update { $0.setNote(noteID, title: "Runbook v2", text: "Step 1 & 2 done") }
        await modelA.pushNow()
        XCTAssertEqual(modelB.workspace.block(noteID)?.kind, .note(title: "Runbook v2", text: "Step 1 & 2 done"))
        XCTAssertEqual(storeB.load(for: profile.id)?.block(noteID)?.kind, .note(title: "Runbook v2", text: "Step 1 & 2 done"))
    }

    /// Regression test for real-device bug report:
    /// 1) Mac 1 has existing terminals (Claude, Antigravity).
    /// 2) User opens a new terminal on Mac 2 (switching active workspace to Mac 2).
    /// 3) Old panes on Mac 1 MUST be released so moving a block to Mac 1 or tapping Claude/Antigravity from the Hub
    ///    opens the EXISTING terminals instead of spawning unwanted new terminals on Mac 1!
    /// 4) Switching back to Mac 1 via `app.open(mac1)` restores Mac 1's workspace cleanly with zero new terminals.
    /// 5) `app.selectDesktopComputer(mac2)` switches the Remote Desktop target independently.
    func testSwitchingBetweenComputersReleasesOldPanesAndReopensExistingTerminalsWithoutCreatingNewOnes() async throws {
        let world1 = HostSessionTests.World()
        world1.sessions = [
            ["id": "claude-1", "name": "Claude", "agent": "claude"],
            ["id": "agy-1", "name": "Antigravity", "agent": "antigravity"],
        ]
        let world2 = HostSessionTests.World()
        world2.sessions = [["id": "mac2-term-1", "name": "Mac 2 Term"]]

        let profiles = ProfileStore(url: dir.appendingPathComponent("hosts.json"))
        let secrets = InMemorySecretStore()
        let app = AppModel(store: profiles, secrets: secrets, timing: fast, makeWire: { endpoint in
            endpoint.url.port == 2309 ? world2.make() : world1.make()
        })

        let mac1 = try app.add(HostDraft(name: "Mac 1", address: "http://10.0.0.2:2308", key: "sk-aaaa1234-qrstuvwx-mnpqrstu", hostKey: ""))
        let mac2 = try app.add(HostDraft(name: "Mac 2", address: "http://10.0.0.2:2309", key: "sk-bbbb1234-qrstuvwx-mnpqrstu", hostKey: ""))

        // Step 1: Connect Mac 1 and populate its canvas with its 2 existing terminals (Claude & Antigravity).
        app.activate(mac1, connect: false)
        let s1 = try XCTUnwrap(app.sessions[mac1.id])
        await s1.connect()
        XCTAssertEqual(s1.panes.count, 2)
        XCTAssertEqual(world1.sessions.count, 2)

        // Step 2: Connect Mac 2 and open a terminal on Mac 2 -> switches active workspace to Mac 2.
        let s2 = try XCTUnwrap(app.session(for: mac2.id, connect: false))
        await s2.connect()
        app.openTerminal("mac2-term-1", on: mac2)
        XCTAssertEqual(app.session?.profile.id, mac2.id)
        XCTAssertTrue(s1.panes.isEmpty, "replacing Mac 1's workspace must release its dead panes from s1")

        // Step 3: Move Mac 2's block to Mac 1 -> MUST pick an existing terminal on Mac 1, NOT create a 3rd terminal!
        let ws2 = try XCTUnwrap(app.workspace)
        let blockOnMac2 = try XCTUnwrap(ws2.workspace.blocks.first)
        XCTAssertTrue(ws2.switchComputer(of: blockOnMac2.id, to: mac1.id))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(world1.sessions.count, 2, "must NOT create a new terminal on Mac 1 when existing terminals are free")
        let picked = try XCTUnwrap(ws2.pane(for: blockOnMac2.id)?.terminalID)
        XCTAssertTrue(["claude-1", "agy-1"].contains(picked))

        // Step 4: Tap the OTHER existing terminal on Mac 1 from the Hub -> opens that exact terminal, still 0 created!
        let otherExisting = picked == "claude-1" ? "agy-1" : "claude-1"
        app.openTerminal(otherExisting, on: mac1)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(world1.sessions.count, 2, "opening existing Claude/Antigravity terminal must NOT create a new terminal")
        XCTAssertNotNil(app.workspace?.workspace.holder(of: otherExisting, on: app.workspace?.storedComputerID(for: mac1.id)))

        // Step 5: Switch whole canvas back to Mac 1 via `app.open(mac1)` -> restores Mac 1's own workspace cleanly.
        app.open(mac1)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(app.session?.profile.id, mac1.id)
        XCTAssertEqual(world1.sessions.count, 2, "switching back to Mac 1 creates zero new terminals")
        XCTAssertNotNil(app.workspace?.workspace.holder(of: "claude-1", on: nil))
        XCTAssertNotNil(app.workspace?.workspace.holder(of: "agy-1", on: nil))

        // Step 6: Remote Desktop tab computer selector switches independently without disturbing Canvas.
        app.selectDesktopComputer(mac2, connect: false)
        XCTAssertEqual(app.desktopProfile?.id, mac2.id)
        XCTAssertEqual(app.desktopSession?.profile.id, mac2.id)
        XCTAssertEqual(app.session?.profile.id, mac1.id, "switching Remote Desktop computer keeps Canvas primary intact")
    }

    func testSelectAdjacentBlockStepsForwardBackwardAndClampsAtBounds() throws {
        let store = WorkspaceStore(directory: dir)
        let model = WorkspaceModel(session: session(HostSessionTests.World()), store: store)
        model.addNote(title: "N1", text: "")
        model.openPort(3000, path: "/")
        XCTAssertEqual(model.workspace.blocks.count, 3)

        let ids = model.workspace.blocks.map(\.id)
        model.update { $0.focus(ids[0]) }
        XCTAssertFalse(model.selectAdjacentBlock(offset: -1), "clamps at leading edge")
        XCTAssertTrue(model.selectAdjacentBlock(offset: 1))
        XCTAssertEqual(model.workspace.activeTabID, ids[1])
        XCTAssertTrue(model.selectAdjacentBlock(offset: 1))
        XCTAssertEqual(model.workspace.activeTabID, ids[2])
        XCTAssertFalse(model.selectAdjacentBlock(offset: 1), "clamps at trailing edge")
        XCTAssertTrue(model.selectAdjacentBlock(offset: -1))
        XCTAssertEqual(model.workspace.activeTabID, ids[1])
    }
}
